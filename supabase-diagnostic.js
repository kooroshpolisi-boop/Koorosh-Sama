(() => {
  "use strict";

  if (window.__supabaseDiagnosticInstalled) return;
  window.__supabaseDiagnosticInstalled = true;

  const logs = [];
  const originalFetch = window.fetch.bind(window);

  const addLog = (entry) => {
    logs.push({
      time: new Date().toLocaleTimeString("fa-IR"),
      ...entry
    });

    if (logs.length > 200) logs.shift();
    renderLogs();
  };

  const safeText = (value) => {
    try {
      return typeof value === "string"
        ? value
        : JSON.stringify(value);
    } catch {
      return String(value);
    }
  };

  window.fetch = async function (...args) {
    const request = args[0];
    const url = typeof request === "string"
      ? request
      : request?.url || "";

    const match = url.match(/\/rest\/v1\/rpc\/([^/?]+)/i);

    if (!match) {
      return originalFetch(...args);
    }

    const functionName = decodeURIComponent(match[1]);
    const started = performance.now();

    try {
      const response = await originalFetch(...args);
      const duration = Math.round(performance.now() - started);

      let responseText = "";

      try {
        responseText = await response.clone().text();
      } catch (error) {
        responseText = "خواندن پاسخ ناموفق بود: " + error.message;
      }

      addLog({
        type: response.ok ? "success" : "http-error",
        function: functionName,
        status: response.status,
        duration,
        response: responseText.slice(0, 3000)
      });

      return response;
    } catch (error) {
      addLog({
        type: "network-error",
        function: functionName,
        status: "NETWORK ERROR",
        duration: Math.round(performance.now() - started),
        response: error?.message || String(error)
      });

      throw error;
    }
  };

  window.addEventListener("error", (event) => {
    addLog({
      type: "javascript-error",
      function: "JavaScript",
      status: "JS ERROR",
      response: event.message || "خطای ناشناخته",
      source: event.filename || "",
      line: event.lineno || 0
    });
  });

  window.addEventListener("unhandledrejection", (event) => {
    addLog({
      type: "promise-error",
      function: "Promise",
      status: "UNHANDLED REJECTION",
      response: safeText(event.reason)
    });
  });

  let panel;
  let content;
  let counter;

  function renderLogs() {
    if (!content) return;

    counter.textContent = String(logs.length);

    if (!logs.length) {
      content.textContent = "هنوز خطایی ثبت نشده است.";
      return;
    }

    content.replaceChildren();

    logs.slice().reverse().forEach((item) => {
      const card = document.createElement("div");
      card.style.cssText =
        "padding:9px;margin:7px 0;border:1px solid #444;" +
        "border-radius:8px;background:#171717;color:#eee;" +
        "font-size:12px;direction:rtl;overflow-wrap:anywhere;";

      const title = document.createElement("div");
      title.style.cssText = "font-weight:bold;margin-bottom:5px;";
      title.textContent =
        `${item.time} | ${item.function} | ${item.status}`;

      const details = document.createElement("pre");
      details.style.cssText =
        "white-space:pre-wrap;overflow-wrap:anywhere;" +
        "font:11px/1.7 monospace;color:#ddd;margin:0;";

      details.textContent = [
        item.duration !== undefined
          ? `زمان: ${item.duration}ms`
          : "",
        item.source ? `فایل: ${item.source}` : "",
        item.line ? `خط: ${item.line}` : "",
        item.response || ""
      ].filter(Boolean).join("\n");

      card.append(title, details);
      content.appendChild(card);
    });
  }

  function createPanel() {
    if (document.getElementById("supabase-diagnostic-widget")) return;

    const style = document.createElement("style");
    style.textContent = `
      #supabase-diagnostic-widget {
        position: fixed !important;
        top: 8px !important;
        left: 8px !important;
        right: auto !important;
        bottom: auto !important;
        z-index: 2147483000 !important;
        direction: rtl !important;
        font-family: Tahoma, sans-serif !important;
        pointer-events: none !important;
      }

      #supabase-diagnostic-widget * {
        box-sizing: border-box;
      }

      #supabase-diagnostic-toggle {
        pointer-events: auto !important;
        border: 1px solid #555 !important;
        border-radius: 20px !important;
        background: #202124 !important;
        color: white !important;
        padding: 7px 12px !important;
        font-size: 11px !important;
        cursor: pointer !important;
        box-shadow: 0 2px 9px #0005 !important;
      }

      #supabase-diagnostic-panel {
        pointer-events: auto !important;
        display: none;
        width: min(340px, calc(100vw - 16px)) !important;
        max-height: 42vh !important;
        margin-top: 7px !important;
        overflow: hidden !important;
        border: 1px solid #555 !important;
        border-radius: 12px !important;
        background: #101114 !important;
        color: white !important;
        box-shadow: 0 5px 22px #0008 !important;
      }

      #supabase-diagnostic-panel.open {
        display: block !important;
      }

      #supabase-diagnostic-content {
        max-height: 30vh !important;
        overflow-y: auto !important;
        padding: 8px !important;
      }

      #supabase-diagnostic-widget button {
        font-family: Tahoma, sans-serif !important;
      }

      @media (max-width: 600px) {
        #supabase-diagnostic-widget {
          top: 6px !important;
          left: 6px !important;
        }

        #supabase-diagnostic-panel {
          width: min(310px, calc(100vw - 12px)) !important;
        }
      }
    `;

    document.head.appendChild(style);

    const root = document.createElement("div");
    root.id = "supabase-diagnostic-widget";

    const toggle = document.createElement("button");
    toggle.id = "supabase-diagnostic-toggle";
    toggle.type = "button";
    toggle.textContent = "🔧 عیب‌یابی ";

    counter = document.createElement("span");
    counter.textContent = "0";
    toggle.appendChild(counter);

    panel = document.createElement("div");
    panel.id = "supabase-diagnostic-panel";

    const toolbar = document.createElement("div");
    toolbar.style.cssText =
      "display:flex;align-items:center;justify-content:space-between;" +
      "gap:6px;padding:9px;border-bottom:1px solid #444;";

    const heading = document.createElement("strong");
    heading.textContent = "گزارش اتصال Supabase";
    heading.style.fontSize = "12px";

    const buttons = document.createElement("div");
    buttons.style.cssText = "display:flex;gap:5px;";

    function makeButton(label, callback) {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = label;
      button.style.cssText =
        "border:1px solid #555;border-radius:6px;" +
        "background:#292929;color:white;padding:5px 8px;" +
        "font-size:11px;cursor:pointer;";
      button.addEventListener("click", callback);
      return button;
    }

    buttons.append(
      makeButton("کپی گزارش", async () => {
        const report = logs.map((item) =>
          [
            `[${item.time}]`,
            item.function,
            item.status,
            item.duration !== undefined
              ? `${item.duration}ms`
              : "",
            item.response || ""
          ].filter(Boolean).join(" | ")
        ).join("\n\n");

        try {
          await navigator.clipboard.writeText(
            report || "هنوز گزارشی ثبت نشده است."
          );
          alert("گزارش کپی شد.");
        } catch {
          alert("کپی خودکار انجام نشد. گزارش را انتخاب و کپی کن.");
        }
      }),
      makeButton("بستن", () => {
        panel.classList.remove("open");
      })
    );

    toolbar.append(heading, buttons);

    content = document.createElement("div");
    content.id = "supabase-diagnostic-content";

    panel.append(toolbar, content);
    root.append(toggle, panel);
    document.body.appendChild(root);

    toggle.addEventListener("click", () => {
      panel.classList.toggle("open");
    });

    renderLogs();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", createPanel, {
      once: true
    });
  } else {
    createPanel();
  }

  console.info("[Supabase Diagnostic] Installed successfully.");
})();
