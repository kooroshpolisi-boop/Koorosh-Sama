
(function () {
  "use strict";

  const report = [];
  const originalFetch = window.fetch;

  function addReport(type, details) {
    const item = {
      time: new Date().toLocaleString(),
      type: type,
      details: details
    };

    report.push(item);
    console.warn("[SUPABASE DIAGNOSTIC]", item);
    renderReport();
  }

  function isRpcRequest(url) {
    return String(url).includes("/rest/v1/rpc/");
  }

  function getRpcName(url) {
    const match = String(url).match(/\/rpc\/([^?]+)/);
    return match ? decodeURIComponent(match[1]) : "unknown";
  }

  window.fetch = async function (...args) {
    const request = args[0];
    const url = typeof request === "string"
      ? request
      : request && request.url
        ? request.url
        : "";

    if (!isRpcRequest(url)) {
      return originalFetch.apply(this, args);
    }

    const rpcName = getRpcName(url);
    const started = Date.now();

    try {
      const response = await originalFetch.apply(this, args);
      const duration = Date.now() - started;

      let responseText = "";

      try {
        responseText = await response.clone().text();
      } catch (e) {
        responseText = "Could not read response body";
      }

      addReport(
        response.ok ? "RPC SUCCESS" : "RPC HTTP ERROR",
        {
          function: rpcName,
          status: response.status,
          statusText: response.statusText,
          durationMs: duration,
          response: responseText.slice(0, 4000)
        }
      );

      return response;

    } catch (error) {
      addReport("RPC NETWORK ERROR", {
        function: rpcName,
        message: error.message || String(error),
        durationMs: Date.now() - started
      });

      throw error;
    }
  };

  window.addEventListener("error", function (event) {
    addReport("JAVASCRIPT ERROR", {
      message: event.message || "Unknown error",
      file: event.filename || "",
      line: event.lineno || "",
      column: event.colno || ""
    });
  });

  window.addEventListener("unhandledrejection", function (event) {
    const reason = event.reason;

    addReport("UNHANDLED PROMISE REJECTION", {
      message: reason && reason.message
        ? reason.message
        : String(reason)
    });
  });

  function renderReport() {
    const output = document.getElementById("supabase-diagnostic-output");
    const count = document.getElementById("supabase-diagnostic-count");

    if (!output) return;

    output.textContent = report.length
      ? JSON.stringify(report, null, 2)
      : "هنوز خطایی ثبت نشده است.";

    if (count) {
      count.textContent = String(report.length);
    }
  }

  function createPanel() {
    if (document.getElementById("supabase-diagnostic-panel")) {
      return;
    }

    const panel = document.createElement("div");
    panel.id = "supabase-diagnostic-panel";

    panel.style.cssText = [
      "position:fixed",
      "bottom:12px",
      "left:12px",
      "right:12px",
      "z-index:999999",
      "background:#171923",
      "color:#fff",
      "border:1px solid #555",
      "border-radius:12px",
      "padding:12px",
      "font:13px sans-serif",
      "box-shadow:0 4px 20px rgba(0,0,0,.4)",
      "max-height:45vh",
      "overflow:auto"
    ].join(";");

    panel.innerHTML = `
      <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap">
        <strong style="flex:1">گزارش عیب‌یابی Supabase</strong>
        <span>خطاها: <b id="supabase-diagnostic-count">0</b></span>
        <button id="supabase-diagnostic-copy"
          style="padding:7px 12px;border:0;border-radius:7px;cursor:pointer">
          کپی گزارش
        </button>
        <button id="supabase-diagnostic-close"
          style="padding:7px 12px;border:0;border-radius:7px;cursor:pointer">
          بستن
        </button>
      </div>
      <pre id="supabase-diagnostic-output"
        style="white-space:pre-wrap;overflow-wrap:anywhere;direction:ltr;text-align:left;font-size:11px;max-height:30vh;overflow:auto;margin-top:10px">
هنوز خطایی ثبت نشده است.
      </pre>
    `;

    document.body.appendChild(panel);

    document.getElementById("supabase-diagnostic-copy")
      .addEventListener("click", async function () {
        const text = JSON.stringify(report, null, 2);

        try {
          await navigator.clipboard.writeText(text);
          this.textContent = "کپی شد!";
        } catch (error) {
          const area = document.createElement("textarea");
          area.value = text;
          document.body.appendChild(area);
          area.select();
          document.execCommand("copy");
          area.remove();
          this.textContent = "کپی شد!";
        }
      });

    document.getElementById("supabase-diagnostic-close")
      .addEventListener("click", function () {
        panel.style.display = "none";
      });

    renderReport();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", createPanel);
  } else {
    createPanel();
  }

  console.log("Supabase Diagnostic Script Loaded");
})();
