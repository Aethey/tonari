const select = selector => document.querySelector(selector);
const motion = select('#motion');
const character = select('#character');
const states = [
  ['work', 720, 'typing on a laptop'],
  ['think', 520, 'thinking'],
  ['coffee', 480, 'taking a coffee break']
];
const options = document.querySelectorAll('.switch button');
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
let paused = reduced.matches;
let state = 0;
let index = 0;
let timer;

function render() {
  clearTimeout(timer);
  const [action, delay, description] = states[state];
  character.src = 'assets/' + action + index + '.webp';
  character.alt = 'Tonari companion ' + description;
  if (paused || document.hidden || (action === 'coffee' && index === 3)) return;
  timer = setTimeout(() => {
    index = (index + 1) % 4;
    render();
  }, delay);
}

function updateMotion() {
  const label = paused ? 'Play animations' : 'Pause animations';
  motion.title = label;
  motion.setAttribute('aria-label', label);
  document.body.classList.toggle('paused', paused);
  render();
}
motion.onclick = () => {
  paused = !paused;
  if (!paused && state === 2) index = 0;
  updateMotion();
};
options.forEach((option, i) => {
  option.onclick = () => {
    state = i;
    index = 0;
    options.forEach(item => item.setAttribute('aria-pressed', item === option));
    render();
  };
});
document.addEventListener('visibilitychange', render);
updateMotion();

const move = select('#move');
move.onclick = () => {
  const onMac = select('.devices').classList.toggle('on-mac');
  select('#traveler').alt = 'Companion on ' + (onMac ? 'Mac' : 'iPhone');
  move.textContent = onMac ? '← Return to iPhone' : 'Move to Mac →';
};

const timeline = select('.timeline');
for (let i = 0; i < 4; i++) {
  const button = document.createElement('button');
  const image = new Image();
  image.src = 'assets/coffee' + i + '.webp';
  image.alt = 'Frame ' + (i + 1);
  button.append(image);
  button.setAttribute('aria-pressed', i === 0);
  button.onclick = () => {
    select('#frame').src = image.src;
    for (const item of timeline.children) item.setAttribute('aria-pressed', item === button);
  };
  timeline.append(button);
}

// Sample sessions are local to this preview.
const tasks = [
  [
    ['Build search', 'Working', 'Storefront', 'Updating results as you type', '12,480'],
    ['Review filters', 'Thinking', 'Storefront · Subtask', 'Checking how empty filters affect results', '3,210'],
    ['Polish icons', 'Waiting', 'Design kit', 'Waiting for approval to export icons', '1,840']
  ],
  [
    ['Fix sign-in', '14:32', 'Storefront', 'Completed · Sign-in flow verified', '8,320'],
    ['Update typography', '10:15', 'Design kit', 'Completed · Text styles updated', '4,610']
  ]
];
const tabs = document.querySelectorAll('.tabs button');
function showTasks(view) {
  tabs.forEach((tab, i) => tab.setAttribute('aria-pressed', view === i));
  const rows = select('.rows');
  rows.replaceChildren();
  tasks[view].forEach(([name, status, project, step, tokens], i) => {
    const item = document.createElement('button');
    const child = !view && i === 1;
    item.innerHTML = '<b>' + (child ? '↳ ' : '') + name + '</b><span>' + status + '</span>';
    item.onclick = () => {
      for (const row of rows.children) row.setAttribute('aria-pressed', row === item);
      select('.detail').innerHTML = '<strong>' + project + '</strong>' + step + '<div>' + tokens + ' tokens</div>';
    };
    rows.append(item);
  });
  rows.firstChild.click();
}
tabs.forEach((tab, i) => tab.onclick = () => showTasks(i));
showTasks(0);

const themes = select('.themes');
['Whiteboard', 'Departures', 'Sticky notes', 'Quest log', 'Focus', 'Tiles'].forEach((name, i) => {
  const button = document.createElement('button');
  button.textContent = name;
  button.setAttribute('aria-pressed', i === 0);
  button.onclick = () => {
    for (const item of themes.children) item.setAttribute('aria-pressed', item === button);
    select('.room').dataset.style = i;
  };
  themes.append(button);
});

// Shortened desktop outings for the website.
const visitor = select('#visitor');
let lastEdge, nextVisit, endVisit, wave;
function hideVisitor() {
  clearTimeout(nextVisit);
  clearTimeout(endVisit);
  clearInterval(wave);
  visitor.hidden = true;
}
function scheduleVisit(delay) {
  hideVisitor();
  if (!paused && !document.hidden) nextVisit = setTimeout(visit, delay);
}
function visit() {
  hideVisitor();
  const choices = ['left', 'right', 'top', 'bottom'].filter(edge => edge !== lastEdge);
  lastEdge = choices[Math.floor(Math.random() * choices.length)];
  visitor.dataset.edge = lastEdge;
  visitor.style.setProperty('--spot', (12 + Math.random() * 76) + '%');
  const sprite = visitor.firstElementChild;
  sprite.src = 'assets/greeting1.webp';
  visitor.hidden = false;
  if (!paused) {
    let frame = 0;
    const frames = [2, 3, 2, 1, 0, 1];
    wave = setInterval(() => {
      sprite.src = 'assets/greeting' + frames[frame++ % frames.length] + '.webp';
    }, 310);
  }
  endVisit = setTimeout(() => scheduleVisit(14000 + Math.random() * 12000), paused ? 2500 : 4600);
}
document.querySelectorAll('.peek').forEach(button => button.onclick = visit);
motion.addEventListener('click', () => scheduleVisit(1200));
document.addEventListener('visibilitychange', () => scheduleVisit(4000));
scheduleVisit(2800);
