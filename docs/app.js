const flowSteps = {
  start: {
    image: "assets/product/onboarding.webp",
    alt: "AIPedometer welcome screen on iPhone",
    label: "First step",
    heading: "Start with a goal you can adjust anytime.",
    copy: "Onboarding explains permissions before asking for Health access.",
  },
  track: {
    image: "assets/product/dashboard.webp",
    alt: "AIPedometer dashboard showing daily progress on iPhone",
    label: "Daily context",
    heading: "See goal, gap, and stats in one clear glance.",
    copy: "Today’s movement, active streak, and metrics stay centered on screen.",
  },
  train: {
    image: "assets/product/active-workout.webp",
    alt: "AIPedometer active outdoor walk screen on iPhone",
    label: "Focused tracking",
    heading: "Keep active sessions legible while moving.",
    copy: "Elapsed time, steps, distance, and calories remain clear under motion.",
  },
  progress: {
    image: "assets/product/badges.webp",
    alt: "AIPedometer earned and locked badges screen on iPhone",
    label: "Milestones",
    heading: "Turn steady movement into earned badges.",
    copy: "Milestones track consistency clearly across Light and Dark modes.",
  },
};

const flowButtons = document.querySelectorAll("[data-flow]");
const flowFrame = document.querySelector(".device-frame");
const flowLabel = document.querySelector("#flow-label");
const flowHeading = document.querySelector("#flow-heading");
const flowCopy = document.querySelector("#flow-copy");

flowSteps.start.preview = document.querySelector("#flow-image");
let activeFlowToken = 0;

async function showFlowStep(key) {
  const token = ++activeFlowToken;
  const step = flowSteps[key];
  if (!step.preview) {
    step.preview = new Image(300, 652);
    step.preview.src = step.image;
    step.preview.alt = step.alt;
    step.preview.id = "flow-image";
  }

  const preview = step.preview;
  preview.loading = "eager";
  flowFrame.setAttribute("aria-busy", "true");
  try {
    await preview.decode();
  } catch {
    if (step.preview === preview) step.preview = null;
    return;
  } finally {
    if (token === activeFlowToken) flowFrame.removeAttribute("aria-busy");
  }
  if (token !== activeFlowToken) return;

  flowFrame.replaceChildren(preview);
  flowLabel.textContent = step.label;
  flowHeading.textContent = step.heading;
  flowCopy.textContent = step.copy;
  for (const button of flowButtons) {
    button.setAttribute("aria-pressed", String(button.dataset.flow === key));
  }
}

for (const button of flowButtons) {
  button.addEventListener("click", () => showFlowStep(button.dataset.flow));
}

const themeToggle = document.querySelector("#theme-toggle");
const themeLabel = themeToggle?.querySelector(".theme-label");
const themeColorMeta = document.querySelector('meta[name="theme-color"]');
const darkQuery = window.matchMedia("(prefers-color-scheme: dark)");

function effectiveTheme() {
  try {
    const saved = localStorage.getItem("aip-theme");
    if (saved === "light" || saved === "dark") return saved;
  } catch {
    // Storage restricted; fall back to media query.
  }
  return darkQuery.matches ? "dark" : "light";
}

function applyTheme(mode) {
  const isDark = mode === "dark";
  document.documentElement.dataset.theme = mode;
  if (themeColorMeta) themeColorMeta.content = isDark ? "#07110f" : "#f4f8f5";
  if (themeToggle) {
    themeToggle.setAttribute("aria-pressed", String(isDark));
    themeToggle.setAttribute("aria-label", isDark ? "Switch to light mode" : "Switch to dark mode");
  }
  if (themeLabel) themeLabel.textContent = isDark ? "Light" : "Dark";
}

applyTheme(effectiveTheme());

themeToggle?.addEventListener("click", () => {
  const next = document.documentElement.dataset.theme === "dark" ? "light" : "dark";
  try {
    localStorage.setItem("aip-theme", next);
  } catch {
    // Ignore restricted storage.
  }
  applyTheme(next);
});

darkQuery.addEventListener("change", () => {
  try {
    if (localStorage.getItem("aip-theme")) return;
  } catch {
    // Ignore.
  }
  applyTheme(darkQuery.matches ? "dark" : "light");
});

const navToggle = document.querySelector("#nav-toggle");
const primaryNav = document.querySelector("#primary-nav");

function setNavOpen(open) {
  if (!navToggle || !primaryNav) return;
  primaryNav.classList.toggle("is-open", open);
  navToggle.setAttribute("aria-expanded", String(open));
}

navToggle?.addEventListener("click", () => {
  const expanded = navToggle.getAttribute("aria-expanded") === "true";
  setNavOpen(!expanded);
  if (!expanded) primaryNav.querySelector("a").focus({ preventScroll: true });
});

primaryNav?.addEventListener("click", (event) => {
  if (event.target instanceof HTMLAnchorElement) setNavOpen(false);
});

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape" && navToggle.getAttribute("aria-expanded") === "true") {
    setNavOpen(false);
    navToggle.focus({ preventScroll: true });
  }
});
