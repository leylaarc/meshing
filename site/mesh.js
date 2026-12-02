(function () {
  const svg = document.getElementById("mesh");
  const title = document.getElementById("cap-title");
  const detail = document.getElementById("cap-detail");
  const ns = "http://www.w3.org/2000/svg";
  const reduce = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  const stories = [
    {
      title: "Made on the phone",
      detail: "You pick a name. Meshing creates the keys here and keeps them in the iPhone keychain. There is no sign-in."
    },
    {
      title: "Sealed to one person",
      detail: "The note is encrypted to their key. A phone that only forwards it cannot open the words."
    },
    {
      title: "A sentence at a time",
      detail: "One message is about a sentence. A longer note leaves as several and shows up in the same chat."
    },
    {
      title: "Kept on the phone",
      detail: "The chat stays on this phone. Keep it, or let it clear after a day, a week, or when you leave Meshing."
    }
  ];

  const wide = [
    { x: 96, y: 230 },
    { x: 330, y: 78 },
    { x: 784, y: 196 },
    { x: 430, y: 392 },
    { x: 196, y: 132 },
    { x: 540, y: 108 },
    { x: 708, y: 300 },
    { x: 292, y: 348 },
    { x: 420, y: 214 },
    { x: 668, y: 92 },
    { x: 148, y: 368 },
    { x: 590, y: 268 }
  ];

  const tall = [
    { x: 70, y: 50 },
    { x: 280, y: 130 },
    { x: 70, y: 270 },
    { x: 250, y: 390 },
    { x: 180, y: 30 },
    { x: 240, y: 210 },
    { x: 40, y: 340 },
    { x: 300, y: 330 },
    { x: 320, y: 60 },
    { x: 140, y: 230 },
    { x: 160, y: 110 },
    { x: 130, y: 410 }
  ];

  const points = stories.concat(Array(wide.length - stories.length).fill(null)).map(function (story, i) {
    return Object.assign({ x: wide[i].x, y: wide[i].y }, story || {});
  });

  const links = [
    [0, 4],
    [4, 8],
    [8, 1],
    [1, 5],
    [5, 9],
    [9, 2],
    [2, 6],
    [6, 11],
    [11, 3],
    [3, 7],
    [7, 10],
    [10, 0],
    [4, 1],
    [4, 10],
    [8, 5],
    [8, 11],
    [8, 0],
    [8, 3],
    [5, 11],
    [6, 9],
    [11, 7]
  ];

  const route = [0, 4, 8, 1, 5, 9, 2, 6, 11, 3, 7, 10];

  let index = 0;
  let timer = 0;
  let frame = 0;
  let token = 0;

  function el(name, attrs) {
    const node = document.createElementNS(ns, name);
    for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
    return node;
  }

  function mark(next) {
    document.querySelectorAll(".node").forEach((group) => {
      const on = Number(group.dataset.i) === next;
      group.classList.toggle("is-hot", on);
      if (!group.hasAttribute("role")) return;
      if (on) group.setAttribute("aria-current", "true");
      else group.removeAttribute("aria-current");
      if (on && !reduce) {
        const dot = group.querySelector(".dot");
        dot.style.animation = "none";
        void dot.getBoundingClientRect();
        dot.style.animation = "";
      }
    });
  }

  function show(next) {
    index = next;
    const point = points[next];
    if (point.title) {
      title.textContent = point.title;
      detail.textContent = point.detail;
    }
    mark(next);
  }

  function pathTo(target) {
    const path = [index];
    let cursor = route.indexOf(index);
    if (cursor < 0) return [index, target];
    while (route[cursor] !== target) {
      cursor = (cursor + 1) % route.length;
      path.push(route[cursor]);
    }
    return path;
  }

  function schedule() {
    clearTimeout(timer);
    if (document.hidden) return;
    timer = setTimeout(function () {
      const facts = route.filter(function (id) { return points[id].title; });
      const at = facts.indexOf(index);
      go(facts[(at + 1) % facts.length]);
    }, reduce ? 4200 : 2600);
  }

  function hopPoint(from, to, t) {
    const lift = 26 + Math.hypot(to.x - from.x, to.y - from.y) * 0.08;
    const midX = (from.x + to.x) / 2;
    const midY = (from.y + to.y) / 2 - lift;
    const u = 1 - Math.pow(1 - t, 3);
    return {
      x: (1 - u) * (1 - u) * from.x + 2 * (1 - u) * u * midX + u * u * to.x,
      y: (1 - u) * (1 - u) * from.y + 2 * (1 - u) * u * midY + u * u * to.y
    };
  }

  function go(next) {
    if (next === index) return;
    const run = ++token;
    clearTimeout(timer);
    cancelAnimationFrame(frame);
    const path = pathTo(next);
    if (reduce) {
      show(next);
      schedule();
      return;
    }
    const traveler = document.getElementById("traveler");
    let seg = 0;

    function hop() {
      if (run !== token) return;
      if (seg >= path.length - 1) {
        traveler.setAttribute("visibility", "hidden");
        show(path[path.length - 1]);
        schedule();
        return;
      }
      const from = points[path[seg]];
      const to = points[path[seg + 1]];
      seg += 1;
      traveler.setAttribute("visibility", "visible");
      const start = performance.now();
      const duration = 520;

      function step(now) {
        if (run !== token) return;
        const t = Math.min(1, (now - start) / duration);
        const point = hopPoint(from, to, t);
        traveler.setAttribute("transform", "translate(" + point.x + " " + point.y + ")");
        if (t < 1) frame = requestAnimationFrame(step);
        else {
          mark(path[seg]);
          hop();
        }
      }

      frame = requestAnimationFrame(step);
    }

    hop();
  }

  let phone = null;

  function draw() {
  links.forEach(function (link) {
    const from = points[link[0]];
    const to = points[link[1]];
    svg.appendChild(el("line", {
      x1: from.x,
      y1: from.y,
      x2: to.x,
      y2: to.y,
      stroke: "#9ed1ff",
      "stroke-width": "2.5",
      "stroke-linecap": "round",
      opacity: "0.45"
    }));
  });

  points.forEach(function (point, i) {
    const group = el("g", {
      class: point.title ? "node" : "node is-quiet",
      "data-i": String(i)
    });
    if (point.title) {
      group.setAttribute("role", "button");
      group.setAttribute("tabindex", "0");
      group.setAttribute("aria-label", point.title);
      group.addEventListener("click", function () { go(i); });
      group.addEventListener("keydown", function (event) {
        if (event.key === "Enter" || event.key === " ") {
          event.preventDefault();
          go(i);
        }
      });
    } else {
      group.setAttribute("aria-hidden", "true");
    }
    if (point.title) {
      group.appendChild(el("circle", { cx: point.x, cy: point.y, r: "36", fill: "transparent" }));
    }
    group.appendChild(el("circle", {
      class: "dot",
      cx: point.x,
      cy: point.y,
      r: point.title ? "14" : "8"
    }));
    svg.appendChild(group);
  });

  const traveler = el("g", {
    id: "traveler",
    visibility: "hidden",
    transform: "translate(" + points[0].x + " " + points[0].y + ")"
  });
  traveler.appendChild(el("circle", { r: "26", fill: "#9ed1ff", opacity: "0.28" }));
  traveler.appendChild(el("circle", { r: "9", fill: "#9ed1ff" }));
  svg.appendChild(traveler);

  }

  function mount() {
    const next = window.matchMedia("(max-width: 700px)").matches;
    if (next === phone) return;
    phone = next;
    token += 1;
    cancelAnimationFrame(frame);
    clearTimeout(timer);
    const coords = phone ? tall : wide;
    svg.setAttribute("viewBox", phone ? "0 0 360 460" : "0 0 880 460");
    svg.replaceChildren();
    points.forEach(function (point, i) {
      point.x = coords[i].x;
      point.y = coords[i].y;
    });
    draw();
    show(0);
    schedule();
  }

  mount();
  window.addEventListener("resize", mount);
  window.matchMedia("(max-width: 700px)").addEventListener("change", mount);

  document.addEventListener("visibilitychange", function () {
    if (document.hidden) {
      clearTimeout(timer);
      token += 1;
      cancelAnimationFrame(frame);
      const moving = document.getElementById("traveler");
      if (moving) moving.setAttribute("visibility", "hidden");
    } else {
      schedule();
    }
  });
})();
