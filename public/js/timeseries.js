document.addEventListener("DOMContentLoaded", () => {
  const canvas = document.getElementById("timeseries-chart");
  if (!canvas) return;

  const state = {
    granularity: "day",
    preset: "90d",
    from: "",
    to: "",
    dataset: "",
    category: "",
    stacked: false,
    moving_average: false,
    compare_prev_year: false
  };

  let chart = null;
  let currentBuckets = [];

  const fmtNumber = (val) =>
    new Intl.NumberFormat("ja-JP", { maximumFractionDigits: 2 }).format(val);

  const updateSummary = (summary) => {
    document.getElementById("summary-count").textContent = `${fmtNumber(summary.total_count)} 件`;
    document.getElementById("summary-total").textContent = fmtNumber(summary.total_amount);
    document.getElementById("summary-average").textContent = fmtNumber(summary.average_amount);

    const diffEl = document.getElementById("summary-diff");
    if (summary.diff_rate === null || summary.diff_rate === undefined) {
      diffEl.textContent = "-";
      diffEl.className = "rq-summary-value";
    } else {
      const sign = summary.diff_rate > 0 ? "+" : "";
      diffEl.textContent = `${sign}${summary.diff_rate}%`;
      diffEl.className =
        summary.diff_rate >= 0 ? "rq-summary-value rq-text-positive" : "rq-summary-value rq-text-negative";
    }
  };

  const buildQuery = () => {
    const params = new URLSearchParams();
    params.set("granularity", state.granularity);
    params.set("preset", state.preset);
    if (state.preset === "custom") {
      if (state.from) params.set("from", state.from);
      if (state.to) params.set("to", state.to);
    }
    if (state.dataset) params.set("dataset", state.dataset);
    if (state.category) params.set("category", state.category);
    if (state.stacked) params.set("stacked", "1");
    if (state.moving_average) params.set("moving_average", "1");
    if (state.compare_prev_year) params.set("compare_prev_year", "1");
    return params.toString();
  };

  const renderChart = (payload) => {
    currentBuckets = payload.buckets || [];
    document.getElementById("filter-from").value = payload.from || "";
    document.getElementById("filter-to").value = payload.to || "";
    document.getElementById("active-range-label").textContent =
      payload.from && payload.to ? `表示期間: ${payload.from} 〜 ${payload.to}` : "";
    updateSummary(payload.summary);

    const chartConfig = {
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
          const idx = elements[0].index;
          const bucket = currentBuckets[idx];
          if (!bucket) return;

          const q = new URLSearchParams();
          q.set("from", bucket.from);
          q.set("to", bucket.to);
          if (state.dataset) q.set("dataset", state.dataset);
          if (state.category) q.set("category", state.category);
          window.location.href = `/records?${q.toString()}`;
        },
        scales: {
          x: {
            stacked: payload.stacked,
            ticks: { maxRotation: 45, autoSkip: true }
          },
          y: {
            stacked: payload.stacked,
            beginAtZero: true
          }
        },
        plugins: {
          legend: { position: "top" },
          tooltip: {
            callbacks: {
              footer: () => "クリックで該当期間の明細を表示"
            }
          },
          zoom: {
            pan: { enabled: true, mode: "x", modifierKey: "shift" },
            zoom: {
              drag: { enabled: true },
              wheel: { enabled: true, modifierKey: "ctrl" },
              mode: "x"
            }
          }
        }
      }
    };

    if (chart) {
      chart.destroy();
    }
    chart = new Chart(canvas.getContext("2d"), chartConfig);
  };

  const fetchAndRender = async () => {
    try {
      const res = await fetch(`/api/timeseries?${buildQuery()}`);
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const payload = await res.json();
      renderChart(payload);
    } catch (err) {
      console.error("Failed to load timeseries:", err);
    }
  };

  // Granularity buttons (DADS solid-fill / outline)
  document.querySelectorAll("#granularity-buttons button").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#granularity-buttons button").forEach((b) => {
        b.dataset.type = "outline";
        b.setAttribute("aria-pressed", "false");
      });
      btn.dataset.type = "solid-fill";
      btn.setAttribute("aria-pressed", "true");
      state.granularity = btn.dataset.granularity;
      fetchAndRender();
    });
  });

  // Preset buttons (DADS solid-fill / outline)
  document.querySelectorAll("#preset-buttons button").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#preset-buttons button").forEach((b) => {
        b.dataset.type = "outline";
        b.setAttribute("aria-pressed", "false");
      });
      btn.dataset.type = "solid-fill";
      btn.setAttribute("aria-pressed", "true");
      state.preset = btn.dataset.preset;
      fetchAndRender();
    });
  });

  // Custom date inputs
  const onDateChange = () => {
    document.querySelectorAll("#preset-buttons button").forEach((b) => {
      b.dataset.type = "outline";
      b.setAttribute("aria-pressed", "false");
    });
    state.preset = "custom";
    state.from = document.getElementById("filter-from").value;
    state.to = document.getElementById("filter-to").value;
    fetchAndRender();
  };
  document.getElementById("filter-from").addEventListener("change", onDateChange);
  document.getElementById("filter-to").addEventListener("change", onDateChange);

  // Selects & checkboxes
  document.getElementById("filter-dataset").addEventListener("change", (e) => {
    state.dataset = e.target.value;
    fetchAndRender();
  });
  document.getElementById("filter-category").addEventListener("change", (e) => {
    state.category = e.target.value;
    fetchAndRender();
  });
  document.getElementById("opt-stacked").addEventListener("change", (e) => {
    state.stacked = e.target.checked;
    fetchAndRender();
  });
  document.getElementById("opt-ma").addEventListener("change", (e) => {
    state.moving_average = e.target.checked;
    fetchAndRender();
  });
  document.getElementById("opt-prev-year").addEventListener("change", (e) => {
    state.compare_prev_year = e.target.checked;
    fetchAndRender();
  });

  // Reset zoom
  document.getElementById("btn-reset-zoom").addEventListener("click", () => {
    if (chart && typeof chart.resetZoom === "function") {
      chart.resetZoom();
    }
  });

  fetchAndRender();
});
