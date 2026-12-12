(() => {
  "use strict";

  if (window.__supabaseDiagnosticInstalled) return;
  window.__supabaseDiagnosticInstalled = true;

  const logs = [];
  const originalFetch = window.fetch.bind(window);

  let root, panel, content, counter, toggle;
  let isDragging = false;
  let moved = false;
  let startX = 0, startY = 0;
  let initialX = 0, initialY = 0;
  let posX = 12, posY = 90;

  const addLog = (entry) => {
    logs.push({
      time: new Date().toLocaleTimeString("fa-IR"),
      ...entry
    });
    if (logs.length > 200) logs.shift();
    renderLogs();
  };

  window.fetch = async (...args) => {
    const req = args[0];
    const url = typeof req === "string" ? req : req?.url || "";
    const match = url.match(/\/rest\/v1\/rpc\/([^/?]+)/i);

    if (!match) return originalFetch(...args);

    const fn = decodeURIComponent(match[1]);
    const started = performance.now();

    try {
      const response = await originalFetch(...args);
      let body = "";

      try {
        body = await response.clone().text();
      } catch (e) {
        body = e.message;
      }

      addLog({
        type: response.ok ? "success" : "error",
        function: fn,
        status: response.status,
        duration: Math.round(performance.now() - started),
        response: body.slice(0, 3000)
      });

      return response;
    } catch (e) {
      addLog({
        type: "network",
        function: fn,
        status: "NETWORK ERROR",
        duration: Math.round(performance.now() - started),
        response: e.message || String(e)
      });
      throw e;
    }
  };

  window.addEventListener("error", e => {
    addLog({
      function: "JavaScript",
      status: "JS ERROR",
      response: e.message
    });
  });

  window.addEventListener("unhandledrejection", e => {
    addLog({
      function: "Promise",
      status: "PROMISE ERROR",
      response: String(e.reason)
    });
  });

  function renderLogs() {
    if (!content) return;

    counter.textContent = logs.length;
    content.replaceChildren();

    if (!logs.length) {
      content.textContent = "هنوز گزارشی ثبت نشده است.";
      return;
    }

    [...logs].reverse().forEach(item => {
      const card = document.createElement("div");
      card.style.cssText =
        "padding:9px;margin:7px 0;background:#191919;" +
        "border:1px solid #444;border-radius:8px;" +
        "color:white;font-size:12px;direction:rtl;";

      const heading = document.createElement("b");
      heading.textContent =
        `${item.time} | ${item.function} | ${item.status}`;

      const detail = document.createElement("pre");
      detail.style.cssText =
        "white-space:pre-wrap;overflow-wrap:anywhere;" +
        "font:11px/1.7 monospace;color:#ddd;";

      detail.textContent =
        `زمان: ${item.duration ?? "-"}ms\n${item.response || ""}`;

      card.append(heading, detail);
      content.appendChild(card);
    });
  }

  function applyPosition() {
    const maxX = Math.max(0, innerWidth - root.offsetWidth);
    const maxY = Math.max(0, innerHeight - root.offsetHeight);

    posX = Math.max(0, Math.min(posX, maxX));
    posY = Math.max(0, Math.min(posY, maxY));

    root.style.left = posX + "px";
    root.style.top = posY + "px";
  }

  function startDrag(e) {
    if (e.target.closest("button") && e.target !== toggle) return;

    isDragging = true;
    moved = false;

    const point = e.touches ? e.touches[0] : e;
    startX = point.clientX;
    startY = point.clientY;
    initialX = posX;
    initialY = posY;

    root.style.transition = "none";

    if (e.cancelable) e.preventDefault();
  }

  function moveDrag(e) {
    if (!isDragging) return;

    const point = e.touches ? e.touches[0] : e;
    const dx = point.clientX - startX;
    const dy = point.clientY - startY;

    if (Math.abs(dx) + Math.abs(dy) > 4) moved = true;

    posX = initialX + dx;
    posY = initialY + dy;

    applyPosition();

    if (e.cancelable) e.preventDefault();
  }

  function endDrag() {
    if (!isDragging) return;

    isDragging = false;
    root.style.transition = "";

    applyPosition();

    if (moved) {
      toggle.dataset.dragged = "true";
      setTimeout(() => {
        toggle.dataset.dragged = "false";
      }, 250);
    }
  }

  function create() {
    if (document.getElementById("supabase-diagnostic-widget")) return;

    const style = document.createElement("style");
    style.textContent = `
      #supabase-diagnostic-widget {
        position:fixed !important;
        left:12px;
        top:90px;
        z-index:2147483000 !important;
        direction:rtl;
        font-family:Tahoma,sans-serif;
        width:max-content;
        max-width:calc(100vw - 24px);
        touch-action:none;
        user-select:none;
        -webkit-user-select:none;
      }

      #supabase-diagnostic-toggle {
        background:#202124;
        color:white;
        border:1px solid #777;
        border-radius:30px;
        padding:10px 15px;
        font-size:12px;
        box-shadow:0 3px 12px #0008;
        cursor:grab;
        touch-action:none;
        white-space:nowrap;
      }

      #supabase-diagnostic-toggle:active {
        cursor:grabbing;
      }

      #supabase-diagnostic-panel {
        display:none;
        width:min(340px,calc(100vw - 24px));
        max-height:45vh;
        margin-top:7px;
        overflow:hidden;
        background:#101114;
        border:1px solid #555;
        border-radius:12px;
        color:white;
        box-shadow:0 5px 20px #0009;
        touch-action:pan-y;
      }

      #supabase-diagnostic-panel.open {
        display:block;
      }

      #supabase-diagnostic-content {
        max-height:34vh;
        overflow-y:auto;
        padding:8px;
        touch-action:pan-y;
        user-select:text;
        -webkit-user-select:text;
      }

      #supabase-diagnostic-widget button {
        font-family:Tahoma,sans-serif;
      }
    `;
    document.head.appendChild(style);

    root = document.createElement("div");
    root.id = "supabase-diagnostic-widget";

    toggle = document.createElement("button");
    toggle.id = "supabase-diagnostic-toggle";
    toggle.type = "button";
    toggle.textContent = "☰ عیب‌یابی ";

    counter = document.createElement("span");
    counter.textContent = "0";
    toggle.appendChild(counter);

    panel = document.createElement("div");
    panel.id = "supabase-diagnostic-panel";

    const toolbar = document.createElement("div");
    toolbar.style.cssText =
      "display:flex;justify-content:space-between;" +
      "align-items:center;padding:9px;gap:6px;" +
      "border-bottom:1px solid #444;";

    const heading = document.createElement("b");
    heading.textContent = "گزارش اتصال Supabase";
    heading.style.fontSize = "12px";

    const actions = document.createElement("div");
    actions.style.display = "flex";
    actions.style.gap = "5px";

    function button(label, callback) {
      const b = document.createElement("button");
      b.type = "button";
      b.textContent = label;
      b.style.cssText =
        "background:#292929;color:white;border:1px solid #555;" +
        "border-radius:6px;padding:6px;font-size:11px;";
      b.addEventListener("click", callback);
      return b;
    }

    actions.append(
      button("کپی گزارش", async () => {
        const report = logs.map(x =>
          `[${x.time}] ${x.function} | ${x.status}\n${x.response || ""}`
        ).join("\n\n");

        try {
          await navigator.clipboard.writeText(
            report || "هنوز گزارشی ثبت نشده است."
          );
          alert("گزارش کپی شد.");
        } catch {
          alert("امکان کپی خودکار وجود نداشت.");
        }
      }),
      button("بستن", () => panel.classList.remove("open"))
    );

    toolbar.append(heading, actions);

    content = document.createElement("div");
    content.id = "supabase-diagnostic-content";

    panel.append(toolbar, content);
    root.append(toggle, panel);
    document.body.appendChild(root);

    toggle.addEventListener("click", () => {
      if (toggle.dataset.dragged === "true") return;
      panel.classList.toggle("open");
    });

    toggle.addEventListener("pointerdown", startDrag);
    window.addEventListener("pointermove", moveDrag, { passive: false });
    window.addEventListener("pointerup", endDrag);
    window.addEventListener("pointercancel", endDrag);

    window.addEventListener("resize", applyPosition);

    applyPosition();
    renderLogs();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", create, { once: true });
  } else {
    create();
  }

  console.info("[Supabase Diagnostic] Floating widget installed.");
})();
