/*
 * public/js/dashboard_widgets.js
 * -----------------------------------------------------------------------------
 * ダッシュボード（/）に配置された複数の timeseries_chart ウィジェットを並列で
 * `/api/timeseries` から取得して Chart.js で描画します。
 */
document.addEventListener("DOMContentLoaded", () => {
  const canvases = document.querySelectorAll("canvas[data-widget-chart]");
  if (!canvases.length) return;

  canvases.forEach(async (canvas) => {
    const widgetId = canvas.dataset.widgetId;
    const apiUrl = canvas.dataset.apiUrl;
    const dataset = canvas.dataset.dataset || "";
    const category = canvas.dataset.category || "";
    const rangeLabel = document.querySelector(`[data-widget-range="${widgetId}"]`);

    try {
      const res = await fetch(apiUrl);
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const payload = await res.json();
      const buckets = payload.buckets || [];

      if (rangeLabel) {
        rangeLabel.textContent =
          payload.from && payload.to
            ? `期間: ${payload.from} 〜 ${payload.to}（合計 ${new Intl.NumberFormat("ja-JP", { maximumFractionDigits: 2 }).format(payload.summary.total_amount)}）`
            : "";
      }

      new Chart(canvas.getContext("2d"), {
        type: "bar",
        data: {
          labels: payload.labels,
          datasets: payload.datasets
        },
        options: {
          responsive: true,
          maintainAspectRatio: false,
          interaction: { mode: "index", intersect: false },
          onClick: (_event, elements) => {
            if (!elements || elements.length === 0) return;
            const bucket = buckets[elements[0].index];
            if (!bucket) return;
            const q = new URLSearchParams();
            q.set("from", bucket.from);
            q.set("to", bucket.to);
            if (dataset) q.set("dataset", dataset);
            if (category) q.set("category", category);
            window.location.href = `/records?${q.toString()}`;
          },
          scales: {
            x: { stacked: payload.stacked, ticks: { maxRotation: 45, autoSkip: true } },
            y: { stacked: payload.stacked, beginAtZero: true }
          },
          plugins: {
            legend: { position: "top" },
            tooltip: {
              callbacks: { footer: () => "クリックで該当期間の明細を表示" }
            }
          }
        }
      });
    } catch (err) {
      if (rangeLabel) rangeLabel.textContent = "グラフの読み込みに失敗しました";
      console.error("Widget chart error:", err);
    }
  });
});
