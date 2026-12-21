import CoreLocation
import Foundation
import Observation

/// Only the foreground phone obtains a location. Neither coordinates nor responses are persisted.
@Observable @MainActor
final class LocalWeather: NSObject, CLLocationManagerDelegate {
    private(set) var enabled = UserDefaults.standard.bool(forKey: "tonari.localWeather")
    private(set) var status = "weather.loading"
    private(set) var report: WindowWeather? {
        didSet { if report != oldValue { changed?() } }
    }
    @ObservationIgnored var changed: (() -> Void)?
    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var locating = false
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var next = Date.distantPast
    @ObservationIgnored private lazy var session = URLSession(configuration: .ephemeral)

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: "tonari.localWeather")
        status = "weather.loading"
        if value { refresh() } else { clear() }
    }

    func foreground(_ value: Bool) {
        active = value
        if value { refresh() } else { cancel() }
    }

    func timeChanged() {
        next = .distantPast
        cancel()
        refresh()
    }

    private func cancel() {
        job?.cancel()
        job = nil
        locating = false
        manager?.stopUpdatingLocation()
    }

    private func clear() {
        cancel()
        report = nil
        next = .distantPast
        manager?.delegate = nil
        manager = nil
    }

    private func refresh() {
        guard active, enabled, job == nil else { return }
        guard let manager else {
            let source = CLLocationManager()
            source.desiredAccuracy = kCLLocationAccuracyReduced
            self.manager = source
            source.delegate = self
            return
        }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            let delay = next.timeIntervalSinceNow
            if delay > 0 && delay <= 1800 { schedule(after: delay); return }
            status = "weather.loading"
            locating = true
            job = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                self?.failed()
            }
            manager.requestLocation()
        default:
            status = "weather.denied"
            report = nil
            next = .distantPast
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager else { return }
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            cancel()
            report = nil
            next = .distantPast
            status = "weather.denied"
        } else { refresh() }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if manager === self.manager && locating { failed() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager, locating, enabled, active else { return }
        guard let fix = locations.last, fix.horizontalAccuracy >= 0,
              abs(fix.timestamp.timeIntervalSinceNow) < 1800,
              CLLocationCoordinate2DIsValid(fix.coordinate) else { failed(); return }
        cancel()
        let south = fix.coordinate.latitude < 0
        let lat = (fix.coordinate.latitude * 10).rounded() / 10
        let lon = (fix.coordinate.longitude * 10).rounded() / 10
        if report?.south != south { report = WindowWeather(south: south) }
        job = Task { [weak self, session] in
            do {
                let result = try await Self.fetch(latitude: lat, longitude: lon, south: south, session: session)
                guard !Task.isCancelled, let self else { return }
                self.report = result
                self.status = "weather.ready"
                self.schedule(after: 1800)
            } catch {
                if !Task.isCancelled { self?.failed() }
            }
        }
    }

    private func failed() {
        cancel()
        status = "weather.failed"
        if let report { self.report = WindowWeather(south: report.south) }
        schedule(after: 600)
    }

    private func schedule(after delay: TimeInterval) {
        next = Date.now.addingTimeInterval(delay)
        job = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(5)) } catch { return }
            self?.job = nil
            self?.next = .distantPast
            self?.refresh()
        }
    }

    nonisolated private struct Forecast: Decodable {
        struct Current: Decodable {
            let time, weather_code, cloud_cover, is_day: Int
        }
        struct Daily: Decodable { let sunrise, sunset: [Int?] }
        let current: Current
        let daily: Daily
    }

    nonisolated private static func fetch(latitude: Double, longitude: Double, south: Bool,
                                          session: URLSession) async throws -> WindowWeather {
        let endpoint = "https://api.open-meteo.com/v1/forecast?latitude=\(latitude)&longitude=\(longitude)"
            + "&current=weather_code,cloud_cover,is_day&daily=sunrise,sunset&timezone=auto&timeformat=unixtime&forecast_days=1"
        guard let url = URL(string: endpoint) else { throw URLError(.badURL) }
        let (data, response) = try await session.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                                                     timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let forecast = try JSONDecoder().decode(Forecast.self, from: data)
        let now = forecast.current
        guard (0...100).contains(now.cloud_cover), (0...99).contains(now.weather_code),
              abs(Date.now.timeIntervalSince1970 - Double(now.time)) < 3600 else { throw URLError(.cannotParseResponse) }
        return WindowWeather(south: south, observed: now.time, code: now.weather_code, clouds: now.cloud_cover,
                             day: now.is_day == 1, sunrise: forecast.daily.sunrise.first ?? nil,
                             sunset: forecast.daily.sunset.first ?? nil)
    }
}
