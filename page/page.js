const nav = document.querySelector('.nav');
const toggle = nav.querySelector('.nav__toggle');

function setMenu(open) {
  nav.classList.toggle('is-open', open);
  toggle.setAttribute('aria-expanded', String(open));
  if (open) nav.querySelector('.nav__links a').focus();
}

toggle.addEventListener('click', () => setMenu(!nav.classList.contains('is-open')));
document.addEventListener('click', event => {
  if (!toggle.contains(event.target)) setMenu(false);
});
nav.addEventListener('focusout', event => {
  if (event.relatedTarget && !nav.contains(event.relatedTarget)) setMenu(false);
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && nav.classList.contains('is-open')) {
    setMenu(false);
    toggle.focus();
  }
});

// Highlight just the section at the center of the window.
const links = [...nav.querySelectorAll('.nav__links a')];
const sections = links.map(link => document.querySelector(link.hash));
function highlightSection() {
  const current = sections.findLastIndex(section => section.getBoundingClientRect().top <= innerHeight / 2);
  links.forEach((link, index) => {
    if (index === current) link.setAttribute('aria-current', 'location');
    else link.removeAttribute('aria-current');
  });
}
document.addEventListener('scrollend', highlightSection);
window.addEventListener('resize', highlightSection);
window.addEventListener('load', highlightSection);

const item = document.querySelector('.menu-item');
const popover = document.querySelector('#popover');
function setPopover(open) {
  popover.inert = !open;
  item.setAttribute('aria-expanded', String(open));
}
item.addEventListener('click', () => {
  setPopover(popover.inert);
});
document.querySelector('.hero__art').addEventListener('click', event => {
  if (!item.contains(event.target) && !popover.contains(event.target)) setPopover(false);
});
document.querySelector('.hero__art').addEventListener('keydown', event => {
  if (event.key === 'Escape' && !popover.inert) {
    setPopover(false);
    item.focus();
  }
});

const clocks = document.querySelectorAll('.hero__art time');
const timeFormat = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });
function showTime() {
  const now = new Date();
  for (const clock of clocks) {
    clock.dateTime = now.toISOString();
    clock.textContent = timeFormat.format(now);
  }
}
showTime();
setInterval(showTime, 15000);

const tabs = document.querySelectorAll('.tabs button');
for (const tab of tabs) {
  tab.addEventListener('click', () => {
    for (const other of tabs) {
      other.setAttribute('aria-pressed', String(other === tab));
      document.getElementById(other.getAttribute('aria-controls')).hidden = other !== tab;
    }
  });
}

const command = document.querySelector('#command');
for (const button of document.querySelectorAll('[data-copy]')) {
  const label = button.querySelector('span');
  const initial = label.textContent;
  let timeout;
  button.addEventListener('click', async () => {
    clearTimeout(timeout);
    try {
      await navigator.clipboard.writeText(command.textContent);
      label.textContent = 'Copied';
    } catch {
      command.scrollIntoView({ block: 'center' });
      const selection = window.getSelection();
      const range = document.createRange();
      range.selectNodeContents(command);
      selection.removeAllRanges();
      selection.addRange(range);
      const copyLabel = document.querySelector('.command span');
      copyLabel.textContent = 'Press ⌘C';
      setTimeout(() => { copyLabel.textContent = ''; }, 4000);
    }
    timeout = setTimeout(() => { label.textContent = initial; }, 2200);
  });
}

// The chapters also work by click or keyboard while the desktop tour is pinned.
const tour = document.querySelector('#runway');
const steps = tour.querySelectorAll('.mo-pc__step');
function updateSteps() {
  steps.forEach((step, index) => {
    const heading = step.querySelector('h3');
    let button = heading.querySelector('button');
    if (!tour.classList.contains('is-live')) {
      if (button) heading.textContent = button.textContent;
      return;
    }
    if (!button) {
      button = document.createElement('button');
      button.textContent = heading.textContent;
      heading.replaceChildren(button);
      button.addEventListener('click', () => {
        const distance = tour.offsetHeight - window.innerHeight;
        window.scrollTo(0, tour.offsetTop + distance * index / (steps.length - 1));
      });
    }
    button.setAttribute('aria-expanded', String(step.classList.contains('is-on')));
  });
}
new MutationObserver(updateSteps).observe(tour, { subtree: true, attributeFilter: ['class'] });
updateSteps();

// Keep the integrations beside the dashboard when the hero stacks.
const sources = document.querySelector('.sources');
const compact = matchMedia('(max-width: 959px)');
function placeSources() {
  document.querySelector(compact.matches ? '.dashboard .wrap' : '.hero .wrap').append(sources);
}
placeSources();
compact.addEventListener('change', placeSources);
document.documentElement.dataset.ready = '1';
