/*
 * public/js/logs_viewer.js
 * -----------------------------------------------------------------------------
 * /logs 画面の時間帯別レベル積み上げ棒グラフ（Chart.js）と、
 * 棒クリックによる時間帯ドリルダウン絞り込みを制御します。
 */
(function () {
  "use strict";

  const LEVEL_COLORS = {
    FATAL: "#7f1d1d",
    ERROR: "#dc2626",
    WARN: "#f59e0b",
    INFO: "#2563eb",
    DEBUG: "#64748b",
    UNKNOWN: "#94a3b8"
  };

  const GRAN_LABELS = {
    "10sec": "10秒",
    "1min": "1分",
    "5min": "5分",
    "10min": "10分",
    "hour": "1時間",
    "day": "日別"
  };

  const NEXT_DRILL_GRAN = {
    "day": "hour",
    "hour": "5min",
    "10min": "1min",
    "5min": "1min",
    "1min": "10sec",
    "10sec": "10sec"
  };

  function init() {
    const canvas = document.getElementById("logs-timeseries-canvas");
    if (!canvas || typeof Chart === "undefined") return;

    const endpoint = canvas.dataset.endpoint;
    const baseFilters = JSON.parse(canvas.dataset.baseFilters || "{}");
    const granularity = canvas.dataset.granularity || "hour";
    const metaEl = document.getElementById("log-chart-meta");

    fetch(endpoint)
      .then((res) => {
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        return res.json();
      })
      .then((data) => {
        const buckets = data.buckets || [];
        if (!buckets.length) {
          if (metaEl) metaEl.textContent = "表示対象のログデータがありません。";
          return;
        }

        const granLabel = GRAN_LABELS[data.granularity] || data.granularity;
        const reqLabel = GRAN_LABELS[data.requested_granularity] || data.requested_granularity;
        if (metaEl) {
          let msg = `集計粒度: ${granLabel}（${buckets.length} 区間 / 計 ${data.summary.total_count} 件） — 棒をクリックするとその時間帯へ絞り込みます`;
          if (data.requested_granularity && data.requested_granularity !== data.granularity) {
            msg += ` ※ 期間が広いため「${granLabel}」で表示中（棒をクリックして期間を絞ると「${reqLabel}」で表示できます）`;
          }
          metaEl.textContent = msg;
        }

        const datasets = (data.datasets || []).map((ds) => ({
          label: ds.label,
          data: ds.data,
          backgroundColor: LEVEL_COLORS[ds.level] || "#94a3b8",
          borderWidth: 0,
          borderRadius: 2
        }));

        new Chart(canvas.getContext("2d"), {
          type: "bar",
          data: {
            labels: data.labels || [],
            datasets: datasets
          },
          options: {
            responsive: true,
            maintainAspectRatio: false,
            interaction: { mode: "index", intersect: false },
            onClick: (_evt, elements) => {
              if (!elements || !elements.length) return;
              const idx = elements[0].index;
              const bucket = buckets[idx];
              if (!bucket) return;

              const nextParams = new URLSearchParams();
              Object.entries(baseFilters).forEach(([k, v]) => {
                if (v !== null && v !== undefined && String(v) !== "") nextParams.set(k, String(v));
              });
              nextParams.set("from", bucket.from);
              nextParams.set("to", bucket.to);
              // 棒クリック時に 1 段階細かい粒度へ自動ドリルダウン
              const nextGran = NEXT_DRILL_GRAN[data.granularity] || granularity;
              nextParams.set("granularity", nextGran);
              window.location.href = `/logs?${nextParams.toString()}`;
            },
            plugins: {
              legend: { position: "bottom" },
              tooltip: { mode: "index", intersect: false }
            },
            scales: {
              x: { stacked: true, ticks: { maxRotation: 45, autoSkip: true } },
              y: { stacked: true, beginAtZero: true, ticks: { precision: 0 } }
            }
          }
        });
      })
      .catch((err) => {
        if (metaEl) metaEl.textContent = `グラフの読み込みに失敗しました: ${err.message}`;
      });
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init);
  } else {
    init();
  }
})();
