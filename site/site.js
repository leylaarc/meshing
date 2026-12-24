(function () {
  const toggle = document.querySelector(".nav-toggle");
  const nav = document.getElementById("site-nav");
  const reduce = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  if (toggle && nav) {
    function setOpen(open) {
      toggle.setAttribute("aria-expanded", String(open));
      document.body.classList.toggle("nav-open", open);
    }

    toggle.addEventListener("click", function () {
      setOpen(toggle.getAttribute("aria-expanded") !== "true");
    });

    nav.querySelectorAll("a").forEach(function (link) {
      link.addEventListener("click", function () {
        setOpen(false);
      });
    });

    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape") setOpen(false);
    });

    window.matchMedia("(min-width: 861px)").addEventListener("change", function (event) {
      if (event.matches) setOpen(false);
    });
  }

  const rig = document.querySelector(".rig");
  if (rig) {
    rig.querySelectorAll(".phone").forEach(function (phone) {
      phone.addEventListener("click", function () {
        const back = rig.querySelector(".phone-back img");
        const front = rig.querySelector(".phone-front img");
        const src = back.getAttribute("src");
        const alt = back.getAttribute("alt");
        back.setAttribute("src", front.getAttribute("src"));
        back.setAttribute("alt", front.getAttribute("alt"));
        front.setAttribute("src", src);
        front.setAttribute("alt", alt);
        rig.classList.toggle("is-swapped");
      });
    });
  }

  document.querySelectorAll("[data-tabs]").forEach(function (root) {
    const tabs = Array.from(root.querySelectorAll("[role='tab']"));
    const panels = Array.from(root.querySelectorAll("[data-panel]"));

    function show(id) {
      tabs.forEach(function (tab) {
        const on = tab.getAttribute("data-tab") === id;
        tab.setAttribute("aria-selected", String(on));
        tab.tabIndex = on ? 0 : -1;
      });
      panels.forEach(function (panel) {
        panel.hidden = panel.getAttribute("data-panel") !== id;
      });
    }

    tabs.forEach(function (tab) {
      tab.addEventListener("click", function () {
        show(tab.getAttribute("data-tab"));
      });
      tab.addEventListener("keydown", function (event) {
        const index = tabs.indexOf(tab);
        if (event.key !== "ArrowRight" && event.key !== "ArrowLeft") return;
        event.preventDefault();
        const next = event.key === "ArrowRight"
          ? tabs[(index + 1) % tabs.length]
          : tabs[(index - 1 + tabs.length) % tabs.length];
        next.focus();
        show(next.getAttribute("data-tab"));
      });
    });
  });

  const places = {
    construction: {
      from: "Crew",
      to: "Office",
      caption: "A note from the yard to the office",
      title: "Crews across a yard or a structure.",
      detail: "A short note from one end of the site to the other, when coverage is incomplete and people are not standing together."
    },
    mining: {
      from: "Face",
      to: "Gate",
      caption: "A note from the face to the gate",
      title: "Work that sits past ordinary radio.",
      detail: "People spread through a site, with no reliable mobile service, still need a way to pass a sealed note."
    },
    agriculture: {
      from: "Field",
      to: "Barn",
      caption: "A note from the field to the barn",
      title: "A farm is larger than a room.",
      detail: "Staff in the field and staff at the buildings can write when the network does not reach the whole property."
    },
    remote: {
      from: "Camp",
      to: "Post",
      caption: "A note across a site with no carrier",
      title: "A site with no carrier at all.",
      detail: "The same phones, the same seal, and nodes that stay in place so the note can cross the gap."
    }
  };

  const placeRoot = document.querySelector("[data-places]");
  if (placeRoot) {
    const fromLabel = document.getElementById("plate-from");
    const toLabel = document.getElementById("plate-to");
    const caption = document.getElementById("plate-caption");
    const title = document.getElementById("place-title");
    const detail = document.getElementById("place-detail");

    placeRoot.querySelectorAll("button").forEach(function (button) {
      button.addEventListener("click", function () {
        const place = places[button.getAttribute("data-place")];
        if (!place) return;
        placeRoot.querySelectorAll("button").forEach(function (other) {
          other.setAttribute("aria-selected", String(other === button));
        });
        if (fromLabel) fromLabel.textContent = place.from;
        if (toLabel) toLabel.textContent = place.to;
        if (caption) caption.textContent = place.caption;
        if (title) title.textContent = place.title;
        if (detail) detail.textContent = place.detail;
      });
    });
  }

  const passSvg = document.getElementById("pass-mesh");
  if (passSvg) {
    const ns = "http://www.w3.org/2000/svg";
    const status = document.getElementById("pass-status");
    const send = document.getElementById("pass-send");
    const people = [
      { id: "ley", name: "Ley", x: 78, y: 168 },
      { id: "anon", name: "Anon", x: 214, y: 78 },
      { id: "erik", name: "Erik", x: 352, y: 214 },
      { id: "sam", name: "Sam", x: 478, y: 92 },
      { id: "kate", name: "Kate", x: 562, y: 214 }
    ];
    const hops = [
      ["ley", "anon"],
      ["anon", "erik"],
      ["erik", "sam"],
      ["sam", "kate"],
      ["ley", "erik"],
      ["anon", "sam"]
    ];
    const route = ["ley", "anon", "erik", "sam", "kate"];
    let fromId = "ley";
    let toId = "kate";
    let running = false;

    function person(id) {
      return people.find(function (item) { return item.id === id; });
    }

    function el(name, attrs) {
      const node = document.createElementNS(ns, name);
      Object.keys(attrs).forEach(function (key) {
        node.setAttribute(key, attrs[key]);
      });
      return node;
    }

    function paint() {
      passSvg.querySelectorAll(".pass-node").forEach(function (group) {
        const id = group.getAttribute("data-id");
        group.classList.toggle("is-from", id === fromId);
        group.classList.toggle("is-to", id === toId);
        group.classList.remove("is-hop");
      });
      if (status && !running) {
        status.textContent = person(fromId).name + " writes to " + person(toId).name + ".";
      }
    }

    hops.forEach(function (pair) {
      const a = person(pair[0]);
      const b = person(pair[1]);
      passSvg.appendChild(el("line", {
        x1: a.x, y1: a.y, x2: b.x, y2: b.y,
        stroke: "#9ed1ff", "stroke-width": "2", opacity: "0.35"
      }));
    });

    people.forEach(function (item) {
      const group = el("g", {
        class: "pass-node",
        "data-id": item.id,
        role: "button",
        tabindex: "0",
        "aria-label": item.name
      });
      group.appendChild(el("circle", { class: "dot", cx: item.x, cy: item.y, r: "16" }));
      const label = el("text", { x: item.x, y: item.y + 36, "text-anchor": "middle" });
      label.textContent = item.name;
      group.appendChild(label);
      function choose() {
        if (running) return;
        if (fromId === item.id) return;
        if (toId === item.id) {
          toId = fromId;
          fromId = item.id;
        } else if (fromId && toId !== item.id) {
          toId = item.id;
        }
        paint();
      }
      group.addEventListener("click", choose);
      group.addEventListener("keydown", function (event) {
        if (event.key === "Enter" || event.key === " ") {
          event.preventDefault();
          choose();
        }
      });
      passSvg.appendChild(group);
    });

    const packet = el("g", { id: "pass-packet", visibility: "hidden" });
    packet.appendChild(el("circle", { r: "11", fill: "#9ed1ff", opacity: "0.28" }));
    packet.appendChild(el("circle", { r: "4.5", fill: "#9ed1ff" }));
    passSvg.appendChild(packet);

    function pathBetween(start, end) {
      if (start === end) return [start];
      const queue = [[start]];
      const seen = { [start]: true };
      while (queue.length) {
        const path = queue.shift();
        const last = path[path.length - 1];
        const nexts = hops.reduce(function (list, pair) {
          if (pair[0] === last) list.push(pair[1]);
          if (pair[1] === last) list.push(pair[0]);
          return list;
        }, []);
        for (let i = 0; i < nexts.length; i += 1) {
          const next = nexts[i];
          if (seen[next]) continue;
          const grown = path.concat(next);
          if (next === end) return grown;
          seen[next] = true;
          queue.push(grown);
        }
      }
      return route;
    }

    function markHop(id) {
      const group = passSvg.querySelector('.pass-node[data-id="' + id + '"]');
      if (group && id !== fromId && id !== toId) group.classList.add("is-hop");
    }

    function sendNote() {
      if (running) return;
      const path = pathBetween(fromId, toId);
      running = true;
      paint();
      if (status) {
        status.textContent = person(fromId).name + " sends a sealed note to " + person(toId).name + ".";
      }
      if (reduce) {
        path.forEach(markHop);
        running = false;
        if (status) {
          status.textContent = person(toId).name + " can open it. The phones in between cannot.";
        }
        return;
      }
      packet.setAttribute("visibility", "visible");
      let step = 0;

      function hop() {
        if (step >= path.length - 1) {
          packet.setAttribute("visibility", "hidden");
          running = false;
          if (status) {
            status.textContent = person(toId).name + " can open it. The phones in between cannot.";
          }
          return;
        }
        const from = person(path[step]);
        const to = person(path[step + 1]);
        const start = performance.now();
        function frame(now) {
          const t = Math.min(1, (now - start) / 420);
          const x = from.x + (to.x - from.x) * t;
          const y = from.y + (to.y - from.y) * t;
          packet.setAttribute("transform", "translate(" + x + " " + y + ")");
          if (t < 1) requestAnimationFrame(frame);
          else {
            markHop(path[step + 1]);
            step += 1;
            hop();
          }
        }
        requestAnimationFrame(frame);
      }

      const first = person(path[0]);
      packet.setAttribute("transform", "translate(" + first.x + " " + first.y + ")");
      hop();
    }

    if (send) send.addEventListener("click", sendNote);
    paint();
  }
})();
