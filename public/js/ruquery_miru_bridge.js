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
    topics: [],
    currentDataset: "",
    currentFilters: {},
    snapshot: null, // { id, title, description, tags, source_dataset, source_filters, snapshot_date, live_source }
    evidence: null, // { links, suggested_documents, topics, tasks, annotations }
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

  async function loadLogsIntoMiru(filters) {
    const clean = {};
    ["q", "level", "component", "batch_id", "from", "to"].forEach((k) => {
      if (filters[k]) clean[k] = filters[k];
    });

    const qs = new URLSearchParams(clean).toString();
    setBridgeStatus("RuQuery からログを読み込み中...");
    const res = await fetch(`/api/logs.json${qs ? `?${qs}` : ""}`);
    if (!res.ok) throw new Error(`ログ取得に失敗しました (HTTP ${res.status})`);

    const rows = await res.json();
    if (!Array.isArray(rows) || rows.length === 0) {
      setBridgeStatus("対象ログが 0 件でした", true);
      return;
    }

    await feedFileToMiru(JSON.stringify(rows), "ruquery_logs.json");

    bridgeState.currentDataset = "";
    bridgeState.currentFilters = clean;
    bridgeState.snapshot = null;
    bridgeState.mode = "free";
    updateBridgeUI();

    const recordsLink = document.getElementById("rq-records-link");
    if (recordsLink) {
      recordsLink.href = `/logs${qs ? `?${qs}` : ""}`;
      recordsLink.textContent = "ログ一覧を見る";
    }
    setBridgeStatus(`ログ (${rows.length.toLocaleString("ja-JP")} 件) を読み込みました`);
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
    loadEvidenceForCurrentSnapshot().catch(() => {});
  }

  async function fetchTopics() {
    try {
      const res = await fetch("/api/topics");
      if (res.ok) bridgeState.topics = await res.json();
    } catch (_e) {
      bridgeState.topics = [];
    }
  }

  async function loadEvidenceForCurrentSnapshot() {
    if (!bridgeState.snapshot || !bridgeState.snapshot.id) return;
    const res = await fetch(`/api/snapshots/${bridgeState.snapshot.id}/evidence`);
    if (!res.ok) return;
    bridgeState.evidence = await res.json();
    updateBridgeUI();
    renderSidePanel();
  }

  async function linkDocumentToSnapshot(docId, anchorLabel, note) {
    if (!bridgeState.snapshot) return;
    const res = await fetch(`/api/snapshots/${bridgeState.snapshot.id}/evidence`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ document_id: docId, anchor_label: anchorLabel || "", note: note || "" })
    });
    if (!res.ok) {
      const err = await res.json();
      throw new Error(err.error || "紐づけに失敗しました");
    }
    await loadEvidenceForCurrentSnapshot();
    setBridgeStatus("根拠資料を紐づけました");
  }

  async function unlinkEvidence(linkId) {
    if (!bridgeState.snapshot) return;
    const res = await fetch(`/api/snapshots/${bridgeState.snapshot.id}/evidence/${linkId}`, { method: "DELETE" });
    if (!res.ok) throw new Error("解除に失敗しました");
    await loadEvidenceForCurrentSnapshot();
    setBridgeStatus("根拠資料の紐づけを解除しました");
  }

  function renderSidePanel() {
    const body = document.getElementById("rq-side-panel-body");
    if (!body || !bridgeState.snapshot) return;
    body.textContent = "";

    const ev = bridgeState.evidence || { links: [], suggested_documents: [], topics: [], tasks: [], annotations: [] };

    // 1. 紐づけ済み根拠資料
    const linkedSec = el("div", { className: "rq-side-section" }, [
      el("h3", { text: `紐づけ済み根拠資料 (${ev.links.length})` })
    ]);
    if (ev.links.length === 0) {
      linkedSec.appendChild(el("p", { className: "rq-side-item__meta", text: "まだ根拠資料が紐づいていません。下のサジェストや検索から追加できます。" }));
    } else {
      ev.links.forEach((lnk) => {
        linkedSec.appendChild(
          el("div", { className: "rq-side-item" }, [
            el("div", { className: "rq-side-item__head" }, [
              el("a", { href: `/documents/${lnk.document_id}`, target: "_blank", rel: "noopener", text: `[${lnk.doc_type.toUpperCase()}] ${lnk.document_title}` }),
              el("button", {
                type: "button",
                className: "rq-side-mini-btn rq-side-mini-btn--danger",
                text: "解除",
                onclick: () => unlinkEvidence(lnk.id).catch((e) => setBridgeStatus(e.message, true))
              })
            ]),
            lnk.anchor_label ? el("div", { className: "rq-side-item__meta", text: `対象: ${lnk.anchor_label}` }) : null,
            lnk.note ? el("div", { className: "rq-side-item__meta", text: lnk.note }) : null
          ])
        );
      });
    }
    body.appendChild(linkedSec);

    // 2. 関連資料サジェスト & 検索
    const anchorInput = el("input", {
      id: "rq-ev-anchor",
      className: "rq-side-input",
      type: "text",
      placeholder: "紐づけ先ラベル（例: 2026-10-15 / コメント名）"
    });
    const noteInput = el("input", {
      id: "rq-ev-note",
      className: "rq-side-input",
      type: "text",
      placeholder: "関連メモ（任意）"
    });
    const suggestSec = el("div", { className: "rq-side-section" }, [
      el("h3", { text: "根拠資料を紐づける" })
    ]);
    if (ev.annotations && ev.annotations.length > 0) {
      const annSel = el("select", {
        className: "rq-side-input",
        onchange: (e) => { if (e.target.value) anchorInput.value = e.target.value; }
      }, [
        el("option", { value: "", text: "吹き出しコメントからラベルを選ぶ..." }),
        ...ev.annotations.map((txt) => el("option", { value: txt, text: txt.slice(0, 40) }))
      ]);
      suggestSec.appendChild(el("div", { style: "margin-bottom: 6px;" }, [annSel]));
    }
    suggestSec.appendChild(el("div", { style: "margin-bottom: 6px;" }, [anchorInput]));
    suggestSec.appendChild(el("div", { style: "margin-bottom: 8px;" }, [noteInput]));

    if (ev.suggested_documents.length > 0) {
      suggestSec.appendChild(el("div", { className: "rq-side-item__meta", text: "時期・タグが近い資料候補:" }));
      ev.suggested_documents.forEach((doc) => {
        suggestSec.appendChild(
          el("div", { className: "rq-side-item" }, [
            el("div", { className: "rq-side-item__head" }, [
              el("span", { text: `[${doc.doc_type.toUpperCase()}] ${doc.title}` }),
              el("button", {
                type: "button",
                className: "rq-side-mini-btn rq-side-mini-btn--solid",
                text: "紐づけ",
                onclick: () => linkDocumentToSnapshot(doc.id, anchorInput.value, noteInput.value).catch((e) => setBridgeStatus(e.message, true))
              })
            ]),
            el("div", { className: "rq-side-item__meta", text: `${doc.reference_date || "-"} ／ ${doc.reason}` })
          ])
        );
      });
    }

    const searchInput = el("input", { className: "rq-side-input", type: "search", placeholder: "資料をキーワード検索..." });
    const searchResults = el("div", { style: "margin-top: 8px;" });
    const runDocSearch = async () => {
      const q = searchInput.value.trim();
      const res = await fetch(`/api/documents/search?q=${encodeURIComponent(q)}`);
      if (!res.ok) return;
      const docs = await res.json();
      searchResults.textContent = "";
      if (docs.length === 0) {
        searchResults.appendChild(el("div", { className: "rq-side-item__meta", text: "一致する資料がありません" }));
        return;
      }
      docs.slice(0, 8).forEach((doc) => {
        searchResults.appendChild(
          el("div", { className: "rq-side-item" }, [
            el("div", { className: "rq-side-item__head" }, [
              el("span", { text: `[${doc.doc_type.toUpperCase()}] ${doc.title}` }),
              el("button", {
                type: "button",
                className: "rq-side-mini-btn",
                text: "紐づけ",
                onclick: () => linkDocumentToSnapshot(doc.id, anchorInput.value, noteInput.value).catch((e) => setBridgeStatus(e.message, true))
              })
            ]),
            el("div", { className: "rq-side-item__meta", text: doc.reference_date || "-" })
          ])
        );
      });
    };
    suggestSec.appendChild(
      el("div", { className: "rq-side-row", style: "margin-top: 8px;" }, [
        searchInput,
        el("button", { type: "button", className: "rq-side-mini-btn", text: "検索", onclick: runDocSearch })
      ])
    );
    suggestSec.appendChild(searchResults);
    body.appendChild(suggestSec);

    // 3. プロジェクトへ追加
    const topicSec = el("div", { className: "rq-side-section" }, [
      el("h3", { text: "プロジェクト" })
    ]);
    if (ev.topics.length > 0) {
      ev.topics.forEach((tp) => {
        topicSec.appendChild(
          el("div", { style: "margin-bottom: 4px;" }, [
            el("a", { href: `/topics/${tp.id}`, target: "_blank", rel: "noopener", text: `📁 ${tp.title}` })
          ])
        );
      });
    }
    if (bridgeState.topics.length > 0) {
      const topicSel = el("select", { className: "rq-side-input" }, [
        el("option", { value: "", text: "プロジェクトへ追加..." }),
        ...bridgeState.topics.map((tp) => el("option", { value: String(tp.id), text: tp.title }))
      ]);
      topicSec.appendChild(
        el("div", { className: "rq-side-row", style: "margin-top: 6px;" }, [
          topicSel,
          el("button", {
            type: "button",
            className: "rq-side-mini-btn",
            text: "追加",
            onclick: async () => {
              if (!topicSel.value) return;
              const res = await fetch(`/api/topics/${topicSel.value}/items`, {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify({ item_type: "MiruSnapshot", item_id: bridgeState.snapshot.id })
              });
              if (res.ok) {
                await loadEvidenceForCurrentSnapshot();
                setBridgeStatus("プロジェクトへ追加しました");
              }
            }
          })
        ])
      );
    }
    body.appendChild(topicSec);

    // 4. このグラフからタスク登録
    const taskSec = el("div", { className: "rq-side-section" }, [
      el("h3", { text: `関連タスク (${ev.tasks.length})` })
    ]);
    ev.tasks.forEach((tk) => {
      taskSec.appendChild(
        el("div", { className: "rq-side-item" }, [
          el("a", { href: `/tasks?highlight=${tk.id}`, target: "_blank", rel: "noopener", text: `[${tk.status}] ${tk.title}` }),
          tk.due_on ? el("div", { className: "rq-side-item__meta", text: `期限: ${tk.due_on}` }) : null
        ])
      );
    });
    const taskInput = el("input", { className: "rq-side-input", type: "text", placeholder: "次アクションを 1 行で登録..." });
    taskSec.appendChild(
      el("div", { className: "rq-side-row", style: "margin-top: 6px;" }, [
        taskInput,
        el("button", {
          type: "button",
          className: "rq-side-mini-btn rq-side-mini-btn--solid",
          text: "追加",
          onclick: async () => {
            const title = taskInput.value.trim();
            if (!title) return;
            const res = await fetch("/api/tasks", {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({ title: title, status: "next", miru_snapshot_id: bridgeState.snapshot.id })
            });
            if (res.ok) {
              taskInput.value = "";
              await loadEvidenceForCurrentSnapshot();
              setBridgeStatus("タスクを登録しました");
            }
          }
        })
      ])
    );
    body.appendChild(taskSec);
  }

  function updateBridgeUI() {
    const barSelect = document.getElementById("rq-dataset-select");
    if (barSelect && bridgeState.currentDataset) {
      barSelect.value = bridgeState.currentDataset;
    }

    const snapBadge = document.getElementById("rq-snapshot-badge");
    const toggleBtn = document.getElementById("rq-toggle-mode-btn");
    const sideBtn = document.getElementById("rq-side-toggle-btn");
    const sidePanel = document.getElementById("rq-side-panel");
    const recordsLink = document.getElementById("rq-records-link");

    if (bridgeState.snapshot) {
      const modeLabel = bridgeState.mode === "latest" ? "最新データ追従" : `保存時点: ${bridgeState.snapshot.snapshot_date || "-"}`;
      snapBadge.textContent = `📌 ${bridgeState.snapshot.title}（${modeLabel}）`;
      snapBadge.hidden = false;

      if (sideBtn) {
        const cnt = bridgeState.evidence ? bridgeState.evidence.links.length : 0;
        sideBtn.textContent = cnt > 0 ? `関連資料・タスク (${cnt})` : "関連資料・タスク";
        sideBtn.hidden = false;
      }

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
      if (sideBtn) sideBtn.hidden = true;
      if (sidePanel) sidePanel.hidden = true;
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
      loadEvidenceForCurrentSnapshot().catch(() => {});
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
        el("button", {
          id: "rq-side-toggle-btn",
          type: "button",
          className: "rq-bridge-btn",
          text: "関連資料・タスク",
          hidden: "",
          onclick: () => {
            const panel = document.getElementById("rq-side-panel");
            if (!panel) return;
            panel.hidden = !panel.hidden;
            if (!panel.hidden) loadEvidenceForCurrentSnapshot().catch(() => {});
          }
        }),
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

    const sidePanel = el("aside", { id: "rq-side-panel", className: "rq-side-panel", hidden: "" }, [
      el("div", { className: "rq-side-panel__header" }, [
        el("h2", { className: "rq-side-panel__title", text: "関連資料・プロジェクト・タスク" }),
        el("button", {
          type: "button",
          className: "rq-side-mini-btn",
          text: "閉じる",
          onclick: () => { document.getElementById("rq-side-panel").hidden = true; }
        })
      ]),
      el("div", { id: "rq-side-panel-body", className: "rq-side-panel__body" })
    ]);

    document.body.insertBefore(bar, document.body.firstChild);
    document.body.appendChild(dialog);
    document.body.appendChild(sidePanel);
  }

  async function init() {
    buildBridgeDOM();
    try {
      await Promise.all([fetchDatasets(), fetchTopics()]);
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

    if (params.get("source") === "logs") {
      const logFilters = {
        q: params.get("q") || "",
        level: params.get("level") || "",
        component: params.get("component") || "",
        batch_id: params.get("batch_id") || "",
        from: params.get("from") || "",
        to: params.get("to") || ""
      };
      loadLogsIntoMiru(logFilters).catch((err) => setBridgeStatus(err.message, true));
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
