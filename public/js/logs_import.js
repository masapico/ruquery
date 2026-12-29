/*
 * public/js/logs_import.js
 * -----------------------------------------------------------------------------
 * /logs/import のリアルタイムプレビュー制御。
 * ファイル選択時に先頭 64KB だけを読み取り、POST /api/logs/preview を呼んで
 * パース結果テーブルとマッチ率を即座に表示します。
 */
(function () {
  "use strict";

  let cachedSampleText = "";
  let previewTimer = null;

  const LEVEL_BADGE_COLOR = {
    FATAL: "red",
    ERROR: "red",
    WARN: "orange",
    INFO: "blue",
    DEBUG: "gray",
    UNKNOWN: "gray"
  };

  function el(tag, attrs, children) {
    const node = document.createElement(tag);
    if (attrs) {
      Object.entries(attrs).forEach(([k, v]) => {
        if (v === null || v === undefined) return;
        if (k === "text") node.textContent = v;
        else if (k === "className") node.className = v;
        else node.setAttribute(k, v);
      });
    }
    (children || []).forEach((c) => {
      if (c === null || c === undefined) return;
      node.appendChild(typeof c === "string" ? document.createTextNode(c) : c);
    });
    return node;
  }

  function updatePanels() {
    const type = document.getElementById("log-parser-type").value;
    const csvPanel = document.getElementById("panel-csv-tsv");
    const regexPanel = document.getElementById("panel-regex");
    const fieldRegexPanel = document.getElementById("panel-field-regex");
    const saveNameInput = document.getElementById("save-format-name");

    if (csvPanel) csvPanel.hidden = type !== "csv_tsv";
    if (regexPanel) regexPanel.hidden = type !== "regex";
    if (fieldRegexPanel) fieldRegexPanel.hidden = type !== "field_regex";
    if (saveNameInput) saveNameInput.hidden = !(type === "regex" || type === "field_regex" || type === "csv_tsv");
  }

  function collectPreviewPayload() {
    const type = document.getElementById("log-parser-type").value;
    const options = {};
    if (type === "csv_tsv") {
      options.delimiter = document.getElementById("csv-delimiter").value;
      options.time_col = document.getElementById("csv-time-col").value;
      options.level_col = document.getElementById("csv-level-col").value;
      options.component_col = document.getElementById("csv-comp-col").value;
      options.message_col = document.getElementById("csv-msg-col").value;
    } else if (type === "regex") {
      const ml = document.getElementById("log-multiline");
      options.multiline = ml ? ml.checked : true;
    } else if (type === "field_regex") {
      options.time_regex = document.getElementById("fr-time").value;
      options.level_regex = document.getElementById("fr-level").value;
      options.component_regex = document.getElementById("fr-comp").value;
      options.message_regex = document.getElementById("fr-msg").value;
      const ml = document.getElementById("fr-multiline");
      options.multiline = ml ? ml.checked : true;
    }

    return {
      sample_text: cachedSampleText,
      parser_type: type,
      pattern: document.getElementById("log-regex-pattern").value,
      dataset_name: document.getElementById("log-dataset-name").value,
      options: options
    };
  }

  async function runPreview() {
    const statsEl = document.getElementById("preview-stats");
    const errEl = document.getElementById("preview-error");
    const container = document.getElementById("preview-container");
    if (!container) return;

    if (!cachedSampleText.trim()) {
      statsEl.textContent = "ファイルを選択すると自動でプレビューが表示されます。";
      errEl.hidden = true;
      container.textContent = "";
      container.appendChild(el("p", { className: "rq-text-sm rq-text-muted", text: "まだファイルが選択されていません。" }));
      return;
    }

    statsEl.textContent = "プレビュー解析中...";
    errEl.hidden = true;

    try {
      const res = await fetch("/api/logs/preview", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(collectPreviewPayload())
      });
      const data = await res.json();

      if (data.error) {
        errEl.textContent = data.error;
        errEl.hidden = false;
        statsEl.textContent = "解析エラー";
        container.textContent = "";
        return;
      }

      const stats = data.stats || {};
      const headers = stats.headers || [];
      if (headers.length) {
        const dl = document.getElementById("csv-headers-list");
        if (dl) {
          dl.textContent = "";
          headers.forEach((h) => dl.appendChild(el("option", { value: h })));
        }
      }

      statsEl.textContent = `表示: ${stats.parsed_entries || 0} 件（マッチ: ${stats.matched_count || 0} / 未マッチ・補完: ${stats.fallback_count || 0}）`;

      const entries = data.entries || [];
      container.textContent = "";
      if (!entries.length) {
        container.appendChild(el("p", { className: "rq-text-sm rq-text-muted", text: "パース結果が 0 件でした。" }));
        return;
      }

      const tbody = el("tbody");
      entries.forEach((entry) => {
        const isFallback = entry.matched_rule === "fallback";
        const badgeColor = LEVEL_BADGE_COLOR[entry.level] || "gray";
        const firstLine = String(entry.message || "").split("\n")[0];
        const ctxStr = entry.context ? JSON.stringify(entry.context) : "";

        const tr = el("tr", isFallback ? { style: "background: #fffbeb;" } : {}, [
          el("td", { className: "rq-nowrap rq-mono rq-text-xs", text: entry.occurred_at || "-" }),
          el("td", { className: "rq-nowrap" }, [
            el("span", {
              className: "dads-chip-label rq-chip-sm",
              "data-style": "filled-1",
              "data-color": badgeColor,
              text: entry.level || "UNKNOWN"
            })
          ]),
          el("td", { className: "rq-nowrap rq-text-xs", text: entry.component || "（未指定）" }),
          el("td", { className: "rq-mono rq-text-xs", style: "word-break: break-word;" }, [
            document.createTextNode(firstLine),
            ctxStr ? el("div", { className: "rq-text-muted", text: ctxStr }) : null
          ]),
          el("td", { className: "rq-nowrap rq-text-xs rq-text-muted", text: entry.matched_rule || "-" })
        ]);
        tbody.appendChild(tr);
      });

      const tableWrap = el("div", { className: "dads-table rq-table-scroll", "data-size": "dense", "data-row-stripe": "" }, [
        el("table", { className: "dads-table__table", "data-cell-border": "bottom" }, [
          el("thead", {}, [
            el("tr", {}, [
              el("th", { className: "dads-table__col-header rq-nowrap", text: "発生日時" }),
              el("th", { className: "dads-table__col-header rq-nowrap", text: "レベル" }),
              el("th", { className: "dads-table__col-header rq-nowrap", text: "出力元" }),
              el("th", { className: "dads-table__col-header", text: "メッセージ / context" }),
              el("th", { className: "dads-table__col-header rq-nowrap", text: "判定" })
            ])
          ]),
          tbody
        ])
      ]);
      container.appendChild(tableWrap);
    } catch (err) {
      errEl.textContent = `プレビュー取得に失敗しました: ${err.message}`;
      errEl.hidden = false;
    }
  }

  function schedulePreview() {
    clearTimeout(previewTimer);
    previewTimer = setTimeout(runPreview, 250);
  }

  function init() {
    const fileInput = document.getElementById("log-file");
    const typeSelect = document.getElementById("log-parser-type");
    const previewBtn = document.getElementById("btn-run-preview");

    if (!fileInput || !typeSelect) return;

    updatePanels();

    fileInput.addEventListener("change", () => {
      const file = fileInput.files && fileInput.files[0];
      if (!file) {
        cachedSampleText = "";
        runPreview();
        return;
      }

      // 拡張子から CSV/TSV や JSONL を軽く提案（現在 auto のときのみ）
      const lower = file.name.toLowerCase();
      if (typeSelect.value === "auto") {
        if (lower.endsWith(".csv") || lower.endsWith(".tsv")) {
          typeSelect.value = "csv_tsv";
          updatePanels();
        } else if (lower.endsWith(".jsonl") || lower.endsWith(".ndjson")) {
          typeSelect.value = "jsonl";
          updatePanels();
        }
      }

      // 先頭 64KB だけを読み込んでプレビュー
      const slice = file.slice(0, 65536);
      const reader = new FileReader();
      reader.onload = () => {
        cachedSampleText = String(reader.result || "");
        runPreview();
      };
      reader.readAsText(slice, "utf-8");
    });

    typeSelect.addEventListener("change", () => {
      updatePanels();
      schedulePreview();
    });

    ["log-dataset-name", "log-regex-pattern", "log-multiline", "fr-time", "fr-level", "fr-comp", "fr-msg", "fr-multiline", "csv-delimiter", "csv-time-col", "csv-level-col", "csv-comp-col", "csv-msg-col"].forEach((id) => {
      const node = document.getElementById(id);
      if (!node) return;
      node.addEventListener("input", schedulePreview);
      node.addEventListener("change", schedulePreview);
    });

    // fr-multiline と form 送信用の log-multiline チェック状態を同期
    const frMl = document.getElementById("fr-multiline");
    const regMl = document.getElementById("log-multiline");
    if (frMl && regMl) {
      frMl.addEventListener("change", () => { regMl.checked = frMl.checked; });
    }

    // 項目別正規表現プリセットボタン
    document.querySelectorAll(".rq-fr-preset-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        document.getElementById("fr-time").value = btn.dataset.time || "";
        document.getElementById("fr-level").value = btn.dataset.level || "";
        document.getElementById("fr-comp").value = btn.dataset.comp || "";
        document.getElementById("fr-msg").value = btn.dataset.msg || "";
        runPreview();
      });
    });

    if (previewBtn) {
      previewBtn.addEventListener("click", runPreview);
    }

    // 正規表現テンプレート挿入ボタン
    document.querySelectorAll(".rq-regex-tpl-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        const input = document.getElementById("log-regex-pattern");
        if (input) {
          input.value = btn.dataset.pattern || "";
          runPreview();
        }
      });
    });

    // 保存済みプロファイル適用ボタン
    document.querySelectorAll(".rq-apply-format-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        const fmt = JSON.parse(btn.dataset.format || "{}");
        typeSelect.value = fmt.parser_type || "regex";
        updatePanels();
        const opts = fmt.options || {};
        if (fmt.parser_type === "regex") {
          document.getElementById("log-regex-pattern").value = fmt.pattern || "";
          const ml = document.getElementById("log-multiline");
          if (ml) ml.checked = opts.multiline !== false && opts.multiline !== "0";
        } else if (fmt.parser_type === "field_regex") {
          document.getElementById("fr-time").value = opts.time_regex || "";
          document.getElementById("fr-level").value = opts.level_regex || "";
          document.getElementById("fr-comp").value = opts.component_regex || "";
          document.getElementById("fr-msg").value = opts.message_regex || "";
          const ml = document.getElementById("fr-multiline");
          const regMlEl = document.getElementById("log-multiline");
          const checked = opts.multiline !== false && opts.multiline !== "0";
          if (ml) ml.checked = checked;
          if (regMlEl) regMlEl.checked = checked;
        } else if (fmt.parser_type === "csv_tsv") {
          document.getElementById("csv-delimiter").value = opts.delimiter || "";
          document.getElementById("csv-time-col").value = opts.time_col || "";
          document.getElementById("csv-level-col").value = opts.level_col || "";
          document.getElementById("csv-comp-col").value = opts.component_col || "";
          document.getElementById("csv-msg-col").value = opts.message_col || "";
        }
        runPreview();
      });
    });
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init);
  } else {
    init();
  }
})();
