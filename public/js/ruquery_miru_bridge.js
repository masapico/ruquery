/*
 * ruquery_miru_bridge.js
 * -----------------------------------------------------------------------------
 * RuQuery から `/miru/` を配信したときだけ差し込まれる連携ブリッジ。
 * Miru 本体のコードは一切改変せず、以下を実現します:
 *  1. RuQuery のデータセット / 絞り込み結果をファイル操作なしで直接ロード
 *  2. 現在の Miru 画面から `.miru.json` を取得し、RuQuery の DB へ直接保存
 *  3. 保存済みスナップショットの「保存時点」⇄「最新データで再描画」ワンクリック切替
 *  4. RuQuery の明細検索（/records）へのドリルダウン
 */
(function () {
  "use strict";

  const bridgeState = {
    datasets: [],
    currentDataset: "",
    currentFilters: {},
    snapshot: null, // { id, title, description, tags, source_dataset, source_filters, snapshot_date, live_source }
    mode: "free"    // "free" | "snapshot" | "latest"
  };

  function el(tag, attrs, children) {
    const node = document.createElement(tag);
    if (attrs) {
      Object.entries(attrs).forEach(([k, v]) => {
        if (v === null || v === undefined) return;
        if (k === "text") node.textContent = v;
        else if (k === "className") node.className = v;
        else if (k.startsWith("on")) node.addEventListener(k.slice(2), v);
        else node.setAttribute(k, v);
      });
    }
    (children || []).forEach((c) => {
      if (c === null || c === undefined) return;
      node.appendChild(typeof c === "string" ? document.createTextNode(c) : c);
    });
    return node;
  }

  function setBridgeStatus(msg, isError) {
    const statusEl = document.getElementById("rq-bridge-status");
    if (!statusEl) return;
    statusEl.textContent = msg || "";
    statusEl.className = isError ? "rq-bridge-status rq-bridge-status--error" : "rq-bridge-status";
  }

  // Miru のファイル入力コンポーネント（dads-file-upload）へ擬似 File を渡して読み込ませる
  async function feedFileToMiru(text, filename) {
    if (window.customElements && window.customElements.whenDefined) {
      await window.customElements.whenDefined("dads-file-upload");
    }
    const uploader = document.getElementById("file-upload");
    if (!uploader || typeof uploader.addFiles !== "function") {
      throw new Error("Miru のファイル読み込みコンポーネントが見つかりません");
    }
    const file = new File([text], filename, { type: "application/json" });
    uploader.addFiles([file]);
  }

  // Miru の saveProject() を内部呼び出しし、生成される .miru.json の Blob を横取りして文字列で取得
  function captureMiruSnapshotText() {
    return new Promise((resolve, reject) => {
      const saveDialog = document.getElementById("save-dialog");
      if (!saveDialog) {
        reject(new Error("Miru の保存ダイアログが見つかりません"));
        return;
      }

      const origCreateObjectURL = URL.createObjectURL.bind(URL);
      const origAnchorClick = HTMLAnchorElement.prototype.click;
      let captured = false;

      const cleanup = () => {
        URL.createObjectURL = origCreateObjectURL;
        HTMLAnchorElement.prototype.click = origAnchorClick;
      };

      const timer = setTimeout(() => {
        if (!captured) {
          cleanup();
          reject(new Error("スナップショットの生成がタイムアウトしました（データが読み込まれているか確認してください）"));
        }
      }, 15000);

      HTMLAnchorElement.prototype.click = function () {
        if (this.download && this.download.endsWith(".miru.json")) {
          return; // ブラウザへのファイルダウンロードを抑止
        }
        return origAnchorClick.apply(this, arguments);
      };

      URL.createObjectURL = function (blob) {
        if (!captured && blob instanceof Blob && blob.type === "application/json") {
          captured = true;
          clearTimeout(timer);
          cleanup();
          blob.text().then(resolve, reject);
          return "blob:ruquery-captured";
        }
        return origCreateObjectURL(blob);
      };

      try {
        saveDialog.returnValue = "save";
        saveDialog.dispatchEvent(new Event("close"));
      } catch (err) {
        clearTimeout(timer);
        cleanup();
        reject(err);
      }
    });
  }

  async function fetchDatasets() {
    const res = await fetch("/api/datasets");
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const data = await res.json();
    bridgeState.datasets = data.datasets || [];

    const barSelect = document.getElementById("rq-dataset-select");
    const modalSelect = document.getElementById("rq-save-dataset");
    [barSelect, modalSelect].forEach((sel) => {
      if (!sel) return;
      const prev = sel.value;
      sel.textContent = "";
      sel.appendChild(el("option", { value: "", text: sel === barSelect ? "データセットを選択..." : "(紐づけなし)" }));
      bridgeState.datasets.forEach((ds) => {
        sel.appendChild(el("option", { value: ds, text: ds }));
      });
      if (prev && bridgeState.datasets.includes(prev)) sel.value = prev;
    });
  }

  async function loadRecordsIntoMiru(filters) {
    const clean = {};
    ["dataset", "category", "from", "to", "q"].forEach((k) => {
      if (filters[k]) clean[k] = filters[k];
    });

    const qs = new URLSearchParams(clean).toString();
    setBridgeStatus("RuQuery からデータを読み込み中...");
    const res = await fetch(`/api/records.json${qs ? `?${qs}` : ""}`);
    if (!res.ok) throw new Error(`データ取得に失敗しました (HTTP ${res.status})`);

    const rows = await res.json();
    if (!Array.isArray(rows) || rows.length === 0) {
      setBridgeStatus("対象データが 0 件でした", true);
      return;
    }

    const label = clean.dataset || "ruquery_records";
    await feedFileToMiru(JSON.stringify(rows), `${label}.json`);

    bridgeState.currentDataset = clean.dataset || "";
    bridgeState.currentFilters = clean;
    bridgeState.snapshot = null;
    bridgeState.mode = "free";
    updateBridgeUI();
    setBridgeStatus(`「${label}」(${rows.length.toLocaleString("ja-JP")} 件) を読み込みました`);
  }

  async function loadSnapshotIntoMiru(snapshotId, mode) {
    const useLatest = mode === "latest";
    const endpoint = useLatest ? `/api/snapshots/${snapshotId}/latest` : `/api/snapshots/${snapshotId}`;
    setBridgeStatus(useLatest ? "最新データで再描画中..." : "スナップショットを読み込み中...");

    const res = await fetch(endpoint);
    const data = await res.json();
    if (!res.ok) {
      throw new Error(data.error || `HTTP ${res.status}`);
    }

    const filename = `snapshot_${snapshotId}${useLatest ? "_latest" : ""}.miru.json`;
    await feedFileToMiru(data.miru_json, filename);

    bridgeState.snapshot = data;
    bridgeState.currentDataset = data.source_dataset || "";
    bridgeState.currentFilters = data.source_filters || {};
    bridgeState.mode = useLatest ? "latest" : "snapshot";
    updateBridgeUI();

    if (useLatest) {
      setBridgeStatus(`最新データ (${(data.record_count || 0).toLocaleString("ja-JP")} 件) で再描画しました`);
    } else {
      setBridgeStatus(`保存時点 (${data.snapshot_date || "-"}) のスナップショットを復元しました`);
    }
  }

  function updateBridgeUI() {
    const barSelect = document.getElementById("rq-dataset-select");
    if (barSelect && bridgeState.currentDataset) {
      barSelect.value = bridgeState.currentDataset;
    }

    const snapBadge = document.getElementById("rq-snapshot-badge");
    const toggleBtn = document.getElementById("rq-toggle-mode-btn");
    const recordsLink = document.getElementById("rq-records-link");

    if (bridgeState.snapshot) {
      const modeLabel = bridgeState.mode === "latest" ? "最新データ追従" : `保存時点: ${bridgeState.snapshot.snapshot_date || "-"}`;
      snapBadge.textContent = `📌 ${bridgeState.snapshot.title}（${modeLabel}）`;
      snapBadge.hidden = false;

      if (bridgeState.snapshot.live_source) {
        toggleBtn.hidden = false;
        if (bridgeState.mode === "latest") {
          toggleBtn.textContent = "保存時点に戻す";
          toggleBtn.className = "rq-bridge-btn rq-bridge-btn--active";
        } else {
          toggleBtn.textContent = "最新データで再描画";
          toggleBtn.className = "rq-bridge-btn";
        }
      } else {
        toggleBtn.hidden = true;
      }
    } else {
      snapBadge.hidden = true;
      toggleBtn.hidden = true;
    }

    if (recordsLink) {
      const q = new URLSearchParams();
      if (bridgeState.currentDataset) q.set("dataset", bridgeState.currentDataset);
      if (bridgeState.currentFilters.category) q.set("category", bridgeState.currentFilters.category);
      if (bridgeState.currentFilters.from) q.set("from", bridgeState.currentFilters.from);
      if (bridgeState.currentFilters.to) q.set("to", bridgeState.currentFilters.to);
      const qs = q.toString();
      recordsLink.href = qs ? `/records?${qs}` : "/records";
    }
  }

  function openSaveModal() {
    const dialog = document.getElementById("rq-save-dialog");
    const chartTitleInput = document.getElementById("chart-title");
    const chartSubtitleInput = document.getElementById("chart-subtitle");

    const titleEl = document.getElementById("rq-save-title");
    const descEl = document.getElementById("rq-save-desc");
    const tagsEl = document.getElementById("rq-save-tags");
    const dsEl = document.getElementById("rq-save-dataset");
    const overwriteBtn = document.getElementById("rq-save-overwrite");

    const defaultTitle =
      (chartTitleInput && chartTitleInput.value.trim()) ||
      (bridgeState.snapshot && bridgeState.snapshot.title) ||
      (bridgeState.currentDataset ? `${bridgeState.currentDataset} 分析` : "");
    const defaultDesc =
      (chartSubtitleInput && chartSubtitleInput.value.trim()) ||
      (bridgeState.snapshot && bridgeState.snapshot.description) ||
      "";

    titleEl.value = defaultTitle;
    descEl.value = defaultDesc;
    tagsEl.value = (bridgeState.snapshot && bridgeState.snapshot.tags) || "";
    dsEl.value = bridgeState.currentDataset || (bridgeState.snapshot && bridgeState.snapshot.source_dataset) || "";

    if (bridgeState.snapshot && bridgeState.snapshot.id) {
      overwriteBtn.hidden = false;
      overwriteBtn.textContent = `上書き保存 (#${bridgeState.snapshot.id})`;
    } else {
      overwriteBtn.hidden = true;
    }

    dialog.showModal();
  }

  async function saveToRuQuery(overwrite) {
    const dialog = document.getElementById("rq-save-dialog");
    const title = document.getElementById("rq-save-title").value.trim();
    const description = document.getElementById("rq-save-desc").value.trim();
    const tags = document.getElementById("rq-save-tags").value.trim();
    const sourceDataset = document.getElementById("rq-save-dataset").value.trim();

    dialog.close();
    setBridgeStatus("スナップショットを作成して RuQuery に保存中...");

    try {
      const miruJsonText = await captureMiruSnapshotText();
      const payload = {
        title: title,
        description: description,
        tags: tags,
        source_dataset: sourceDataset,
        source_filters: bridgeState.currentFilters,
        miru_json: miruJsonText
      };

      const isUpdate = overwrite && bridgeState.snapshot && bridgeState.snapshot.id;
      const url = isUpdate ? `/api/snapshots/${bridgeState.snapshot.id}` : "/api/snapshots";
      const method = isUpdate ? "PUT" : "POST";

      const res = await fetch(url, {
        method: method,
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload)
      });
      const saved = await res.json();
      if (!res.ok) throw new Error(saved.error || `HTTP ${res.status}`);

      bridgeState.snapshot = saved;
      bridgeState.currentDataset = saved.source_dataset || "";
      bridgeState.mode = "snapshot";
      updateBridgeUI();

      // URL も保存済みスナップショット ID へ同期
      const nextUrl = new URL(window.location.href);
      nextUrl.searchParams.delete("dataset");
      nextUrl.searchParams.delete("mode");
      nextUrl.searchParams.set("snapshot_id", String(saved.id));
      window.history.replaceState({}, "", nextUrl.toString());

      setBridgeStatus(`RuQuery に保存しました（#${saved.id}: ${saved.title}）`);
    } catch (err) {
      console.error(err);
      setBridgeStatus(err.message || "保存に失敗しました", true);
    }
  }

  function buildBridgeDOM() {
    const bar = el("div", { id: "rq-bridge-bar", className: "rq-bridge-bar" }, [
      el("div", { className: "rq-bridge-bar__inner" }, [
        el("a", { href: "/", className: "rq-bridge-brand", text: "← RuQuery" }),
        el("span", { className: "rq-bridge-sep", text: "|" }),
        el("a", { href: "/snapshots", className: "rq-bridge-btn", text: "スナップショット一覧" }),
        el("div", { className: "rq-bridge-group" }, [
          el("select", { id: "rq-dataset-select", className: "rq-bridge-select", "aria-label": "RuQuery データセット" }),
          el("button", {
            type: "button",
            className: "rq-bridge-btn",
            text: "読込",
            onclick: () => {
              const ds = document.getElementById("rq-dataset-select").value;
              if (!ds) {
                setBridgeStatus("データセットを選択してください", true);
                return;
              }
              loadRecordsIntoMiru({ dataset: ds }).catch((err) => setBridgeStatus(err.message, true));
            }
          })
        ]),
        el("span", { id: "rq-snapshot-badge", className: "rq-bridge-badge", hidden: "" }),
        el("button", {
          id: "rq-toggle-mode-btn",
          type: "button",
          className: "rq-bridge-btn",
          hidden: "",
          onclick: () => {
            if (!bridgeState.snapshot) return;
            const nextMode = bridgeState.mode === "latest" ? "snapshot" : "latest";
            loadSnapshotIntoMiru(bridgeState.snapshot.id, nextMode).catch((err) => setBridgeStatus(err.message, true));
          }
        }),
        el("span", { className: "rq-bridge-spacer" }),
        el("span", { id: "rq-bridge-status", className: "rq-bridge-status", role: "status" }),
        el("a", { id: "rq-records-link", href: "/records", target: "_blank", rel: "noopener", className: "rq-bridge-btn", text: "明細を見る" }),
        el("button", {
          type: "button",
          className: "rq-bridge-btn rq-bridge-btn--primary",
          text: "RuQuery に保存",
          onclick: openSaveModal
        })
      ])
    ]);

    const dialog = el("dialog", { id: "rq-save-dialog", className: "rq-dialog" }, [
      el("h2", { text: "RuQuery にスナップショットを保存" }),
      el("div", { className: "rq-field" }, [
        el("label", { for: "rq-save-title", text: "タイトル" }),
        el("input", { id: "rq-save-title", type: "text", placeholder: "例: 2026年Q4 売上推移とスパイク要因" })
      ]),
      el("div", { className: "rq-field" }, [
        el("label", { for: "rq-save-desc", text: "説明・メモ" }),
        el("textarea", { id: "rq-save-desc", placeholder: "このグラフで着目したポイントや背景など" })
      ]),
      el("div", { className: "rq-field" }, [
        el("label", { for: "rq-save-tags", text: "タグ（カンマ区切り）" }),
        el("input", { id: "rq-save-tags", type: "text", placeholder: "例: 月次報告, 営業部, 障害分析" })
      ]),
      el("div", { className: "rq-field" }, [
        el("label", { for: "rq-save-dataset", text: "最新データ追従に紐づけるデータセット" }),
        el("select", { id: "rq-save-dataset" }),
        el("small", { text: "指定すると、後から「最新データで再描画」でコメント時点以降の推移を追えます。" })
      ]),
      el("div", { className: "rq-dialog__actions" }, [
        el("button", {
          type: "button",
          className: "rq-dialog__btn",
          text: "キャンセル",
          onclick: () => document.getElementById("rq-save-dialog").close()
        }),
        el("button", {
          id: "rq-save-overwrite",
          type: "button",
          className: "rq-dialog__btn rq-dialog__btn--secondary",
          text: "上書き保存",
          hidden: "",
          onclick: () => saveToRuQuery(true)
        }),
        el("button", {
          type: "button",
          className: "rq-dialog__btn rq-dialog__btn--primary",
          text: "新規保存",
          onclick: () => saveToRuQuery(false)
        })
      ])
    ]);

    document.body.insertBefore(bar, document.body.firstChild);
    document.body.appendChild(dialog);
  }

  async function init() {
    buildBridgeDOM();
    try {
      await fetchDatasets();
    } catch (err) {
      setBridgeStatus("データセット一覧の取得に失敗しました", true);
    }

    const params = new URLSearchParams(window.location.search);
    const snapshotId = params.get("snapshot_id");
    const mode = params.get("mode") || "snapshot";

    if (snapshotId) {
      loadSnapshotIntoMiru(snapshotId, mode).catch((err) => setBridgeStatus(err.message, true));
      return;
    }

    const filters = {
      dataset: params.get("dataset") || "",
      category: params.get("category") || "",
      from: params.get("from") || "",
      to: params.get("to") || "",
      q: params.get("q") || ""
    };
    if (Object.values(filters).some(Boolean)) {
      loadRecordsIntoMiru(filters).catch((err) => setBridgeStatus(err.message, true));
    }
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init);
  } else {
    init();
  }
})();
