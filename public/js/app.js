/*
 * public/js/app.js
 * -----------------------------------------------------------------------------
 * RuQuery 共通の UX 補助スクリプト。
 * - A-1: フラッシュ通知の閉じるボタン＆自動非表示（ホバー・フォーカス中は一時停止）
 * - A-2: フォーム送信中のボタン無効化・ラベル変更（二重送信防止・bfcache 復元対応）
 * - A-3: ナビゲーションのドロップダウンを外側クリック・Esc で閉じる
 * - A-4: "/" キーでヘッダーの横断検索欄へフォーカス
 * - A-6: 拡張子による Importer 自動選択＆ファイル入力のドラッグ＆ドロップ対応
 * - C-5: バックグラウンド取り込みの進捗ポーリング（/api/imports/:id/status）
 */

(function () {
  "use strict";

  function formatBytes(bytes) {
    if (!Number.isFinite(bytes) || bytes < 0) return "";
    if (bytes < 1024) return `${bytes} B`;
    if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
    return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  }

  /* ---------- A-1: フラッシュ通知 ---------- */

  function initFlashBanners() {
    document.querySelectorAll(".rq-flash").forEach((banner) => {
      const dismissBtn = banner.querySelector("[data-rq-dismiss]");
      const removeBanner = () => {
        if (banner.parentNode) banner.parentNode.removeChild(banner);
      };

      if (dismissBtn) {
        dismissBtn.addEventListener("click", removeBanner);
      }

      const autohideMs = parseInt(banner.dataset.autohide || "", 10);
      if (!Number.isFinite(autohideMs) || autohideMs <= 0) return;

      let timerId = null;
      let remaining = autohideMs;
      let startedAt = 0;

      const startTimer = () => {
        if (timerId !== null || !banner.isConnected) return;
        startedAt = Date.now();
        timerId = window.setTimeout(removeBanner, remaining);
      };

      const pauseTimer = () => {
        if (timerId === null) return;
        window.clearTimeout(timerId);
        timerId = null;
        remaining = Math.max(remaining - (Date.now() - startedAt), 0);
      };

      banner.addEventListener("mouseenter", pauseTimer);
      banner.addEventListener("mouseleave", startTimer);
      banner.addEventListener("focusin", pauseTimer);
      banner.addEventListener("focusout", startTimer);
      startTimer();
    });
  }

  /* ---------- A-2: 送信中の表示（二重送信防止） ---------- */

  function initFormLoading() {
    document.addEventListener("submit", (e) => {
      const form = e.target;
      if (!(form instanceof HTMLFormElement)) return;
      if (e.defaultPrevented) return;

      const shouldShow = form.dataset.loading !== undefined || form.enctype === "multipart/form-data";
      if (!shouldShow) return;

      const btn = form.querySelector('button[type="submit"], input[type="submit"]');
      if (!btn || btn.disabled) return;

      btn.disabled = true;
      if (btn.tagName === "BUTTON") {
        btn.dataset.originalText = btn.textContent;
        btn.textContent = form.dataset.loading || "処理中…";
      } else {
        btn.dataset.originalText = btn.value;
        btn.value = form.dataset.loading || "処理中…";
      }
    });

    // ブラウザの「戻る」(bfcache) で復帰したときにボタン状態を元へ戻す
    window.addEventListener("pageshow", () => {
      document.querySelectorAll("[data-original-text]").forEach((btn) => {
        btn.disabled = false;
        if (btn.tagName === "BUTTON") {
          btn.textContent = btn.dataset.originalText;
        } else {
          btn.value = btn.dataset.originalText;
        }
        delete btn.dataset.originalText;
      });
    });
  }

  /* ---------- A-3: ナビゲーションドロップダウン ---------- */

  function initDropdowns() {
    const getDropdowns = () => Array.from(document.querySelectorAll("[data-rq-dropdown]"));

    document.addEventListener("click", (e) => {
      getDropdowns().forEach((dd) => {
        if (dd.open && !dd.contains(e.target)) {
          dd.open = false;
        }
      });
    });

    document.addEventListener("keydown", (e) => {
      if (e.key !== "Escape") return;
      getDropdowns().forEach((dd) => {
        if (dd.open) dd.open = false;
      });
    });
  }

  /* ---------- A-4: "/" キーで横断検索へフォーカス ---------- */

  function initSearchShortcut() {
    document.addEventListener("keydown", (e) => {
      if (e.key !== "/" || e.ctrlKey || e.metaKey || e.altKey || e.shiftKey) return;

      const target = e.target;
      if (target instanceof HTMLElement) {
        const tag = target.tagName;
        if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || target.isContentEditable) {
          return;
        }
      }

      const searchInput = document.getElementById("rq-global-search");
      if (!searchInput) return;

      e.preventDefault();
      searchInput.focus();
      searchInput.select();
    });
  }

  /* ---------- A-6: 拡張子から Importer 自動選択 & ドラッグ＆ドロップ ---------- */

  function initImporterAutoSelect() {
    document.querySelectorAll("[data-importer-target]").forEach((input) => {
      const select = document.querySelector(input.dataset.importerTarget);
      if (!select) return;

      const hint = input.parentElement ? input.parentElement.querySelector("[data-importer-hint]") : null;

      input.addEventListener("change", () => {
        const file = input.files && input.files[0];
        if (!file) {
          if (hint) {
            hint.textContent = "";
            hint.hidden = true;
          }
          return;
        }

        const dot = file.name.lastIndexOf(".");
        const ext = dot >= 0 ? file.name.slice(dot).toLowerCase() : "";
        let matchedOption = null;

        if (ext) {
          matchedOption = Array.from(select.options).find((opt) => {
            const exts = (opt.dataset.exts || "").split(/\s+/).filter(Boolean);
            return exts.includes(ext);
          });
        }

        const sizeLabel = formatBytes(file.size);
        if (matchedOption) {
          const changed = select.value !== matchedOption.value;
          select.value = matchedOption.value;
          if (hint) {
            hint.textContent = changed
              ? `${file.name}（${sizeLabel}）→ 形式を「${matchedOption.textContent.trim()}」に自動選択しました。`
              : `${file.name}（${sizeLabel}）— 形式: ${matchedOption.textContent.trim()}`;
            hint.hidden = false;
          }
        } else if (hint) {
          hint.textContent = `${file.name}（${sizeLabel}）— 取り込み形式を確認してください。`;
          hint.hidden = false;
        }
      });
    });
  }

  function initFileDragAndDrop() {
    document.querySelectorAll(".rq-file-input").forEach((input) => {
      const stop = (e) => {
        e.preventDefault();
        e.stopPropagation();
      };

      ["dragenter", "dragover"].forEach((evt) => {
        input.addEventListener(evt, (e) => {
          stop(e);
          input.classList.add("is-dragover");
        });
      });

      ["dragleave", "dragend"].forEach((evt) => {
        input.addEventListener(evt, (e) => {
          stop(e);
          input.classList.remove("is-dragover");
        });
      });

      input.addEventListener("drop", (e) => {
        stop(e);
        input.classList.remove("is-dragover");
        const files = e.dataTransfer && e.dataTransfer.files;
        if (!files || files.length === 0) return;

        try {
          const dt = new DataTransfer();
          for (let i = 0; i < files.length; i++) {
            dt.items.add(files[i]);
          }
          input.files = dt.files;
        } catch (_err) {
          // DataTransfer が使えない環境ではネイティブ動作に任せる
          return;
        }

        input.dispatchEvent(new Event("change", { bubbles: true }));
      });
    });
  }

  /* ---------- C-5: バックグラウンド取り込み進捗ポーリング ---------- */

  function initImportProgress() {
    const items = Array.from(document.querySelectorAll("[data-import-watch]"));
    if (items.length === 0) return;

    const state = {
      remaining: items.length,
      hasError: false
    };

    const onJobFinished = (failed) => {
      state.remaining -= 1;
      if (failed) state.hasError = true;
      if (state.remaining <= 0 && !state.hasError) {
        window.setTimeout(() => window.location.reload(), 1500);
      }
    };

    items.forEach((el) => {
      const batchId = el.dataset.importWatch;
      const bar = el.querySelector("[data-import-bar]");
      const pctEl = el.querySelector("[data-import-percent]");
      const msgEl = el.querySelector("[data-import-message]");
      let timerId = null;
      let stopped = false;

      const setMessageWithLinks = (text, links) => {
        if (!msgEl) return;
        msgEl.textContent = text;
        (links || []).forEach(({ url, label }) => {
          if (!url) return;
          msgEl.appendChild(document.createTextNode(" "));
          const link = document.createElement("a");
          link.href = url;
          link.textContent = label;
          msgEl.appendChild(link);
        });
      };

      const poll = async () => {
        if (stopped) return;
        try {
          const res = await fetch(`/api/imports/${encodeURIComponent(batchId)}/status`, {
            headers: { Accept: "application/json" }
          });
          if (!res.ok) {
            throw new Error(`HTTP ${res.status}`);
          }
          const data = await res.json();

          if (typeof data.percent === "number") {
            if (bar) {
              bar.classList.remove("is-indeterminate");
              bar.style.width = `${data.percent}%`;
            }
            if (pctEl) pctEl.textContent = `${data.percent}%`;
          } else if (data.finished && bar) {
            bar.classList.remove("is-indeterminate");
            bar.style.width = "100%";
          }

          if (data.finished) {
            stopped = true;
            if (timerId !== null) window.clearTimeout(timerId);

            if (data.status === "success") {
              if (bar) bar.classList.add("is-success");
              if (pctEl) pctEl.textContent = "完了";
              setMessageWithLinks(
                `完了しました（${Number(data.record_count || 0).toLocaleString()} 件）。まもなく一覧を更新します…`,
                [
                  { url: data.miru_url, label: "Miru で開く" },
                  { url: data.result_url, label: "結果を見る" }
                ]
              );
              onJobFinished(false);
            } else {
              if (bar) bar.classList.add("is-error");
              if (pctEl) pctEl.textContent = "失敗";
              if (msgEl) {
                msgEl.classList.add("rq-text-negative");
                msgEl.textContent = `失敗しました: ${data.error_message || "不明なエラー"}`;
              }
              onJobFinished(true);
            }
            return;
          }

          if (msgEl && data.message) {
            msgEl.textContent = data.message;
          }
        } catch (_err) {
          if (msgEl) {
            msgEl.textContent = "進捗の取得に失敗しました。再試行します…";
          }
        }

        if (!stopped) {
          timerId = window.setTimeout(poll, 1200);
        }
      };

      poll();
    });
  }

  /* ---------- スクロール補助（固定ヘッダーの影・先頭へ戻るボタン） ---------- */

  function initScrollHelpers() {
    const header = document.querySelector(".rq-header");
    const backBtn = document.getElementById("rq-back-to-top");
    if (!header && !backBtn) return;

    let ticking = false;
    const update = () => {
      ticking = false;
      const y = window.scrollY || window.pageYOffset || 0;
      if (header) header.classList.toggle("is-scrolled", y > 4);
      if (backBtn) backBtn.hidden = y < 300;
    };

    window.addEventListener(
      "scroll",
      () => {
        if (!ticking) {
          ticking = true;
          window.requestAnimationFrame(update);
        }
      },
      { passive: true }
    );

    if (backBtn) {
      backBtn.addEventListener("click", () => {
        const reduceMotion = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
        window.scrollTo({ top: 0, behavior: reduceMotion ? "auto" : "smooth" });
      });
    }

    update();
  }

  function init() {
    initFlashBanners();
    initFormLoading();
    initDropdowns();
    initSearchShortcut();
    initImporterAutoSelect();
    initFileDragAndDrop();
    initImportProgress();
    initScrollHelpers();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init);
  } else {
    init();
  }
})();
