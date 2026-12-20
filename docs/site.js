const choices = [...document.querySelectorAll('.choice')];
const preview = document.getElementById('preview');
const frame = document.querySelector('.frame');
const dialog = document.querySelector('dialog');
const full = document.getElementById('full');
const title = document.getElementById('caption');
let selected = 0;
let zoomed = 0;
const number = n => String(n).padStart(2, '0');
const counter = i => number(i + 1) + ' / ' + number(choices.length);
const cycle = n => (n + choices.length) % choices.length;

function render(image, index) {
  const item = choices[index];
  image.src = 'images/' + item.dataset.key + '.png';
  image.alt = item.querySelector('span').textContent;
  if (!matchMedia('(prefers-reduced-motion: reduce)').matches) {
    image.animate([{ opacity: .6, transform: 'translateY(5px)' }, { opacity: 1, transform: 'none' }], {duration: 210, easing:'ease-out'});
  }
}
function choose(index, scroll = false) {
  selected = cycle(index);
  choices.forEach((item, n) => item.setAttribute('aria-pressed', String(n === selected)));
  render(preview, selected);
  frame.dataset.image = choices[selected].dataset.key;
  document.getElementById('position').textContent = counter(selected);
  if (scroll && matchMedia('(max-width:690px)').matches) {
    document.querySelector('.tour-top .controls').scrollIntoView({block:'start'});
  }
}
function show(index) {
  zoomed = cycle(index);
  render(full, zoomed);
  title.textContent = full.alt;
  document.getElementById('step').textContent = counter(zoomed);
  if (!dialog.open) dialog.showModal();
}
function change(direction) {
  if (dialog.open) show(zoomed + direction);
  else choose(selected + direction);
}
choices.forEach((el, n) => el.addEventListener('click', () => choose(n, true)));
document.querySelectorAll('.prev, .next').forEach(el => el.addEventListener('click', () => change(el.classList.contains('next') ? 1 : -1)));
document.querySelectorAll('.shot').forEach(el => el.addEventListener('click', () => show(choices.findIndex(item => item.dataset.key === el.dataset.image))));
dialog.querySelector('.close').addEventListener('click', () => dialog.close());
dialog.addEventListener('click', event => { if (event.target === dialog) dialog.close(); });
document.addEventListener('keydown', event => {
  if (!dialog.open && !event.target.closest('.tour')) return;
  if (event.key === 'ArrowRight' || event.key === 'ArrowLeft') {
    event.preventDefault();
    change(event.key === 'ArrowRight' ? 1 : -1);
    if (!dialog.open && event.target.matches('.choice')) choices[selected].focus({preventScroll:true});
  }
});
for (const el of [frame,full]) {
  let point;
  el.addEventListener('touchstart', e => {point = e.touches.length === 1 ? e.touches[0] : null;}, {passive:true});
  el.addEventListener('touchend', e => {
    if (!point) return;
    const end = e.changedTouches[0], dx = end.clientX-point.clientX, dy = end.clientY-point.clientY;
    if (Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy)*1.5) {
      if (e.cancelable) e.preventDefault();
      change(dx < 0 ? 1 : -1);
    }
    point = null;
  });
}
