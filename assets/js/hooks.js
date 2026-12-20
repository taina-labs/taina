// Hooks mínimos, todo o resto é LiveView. Antes de adicionar um hook novo,
// verifique se um binding nativo (phx-viewport-*, phx-drop-target, JS.*)
// já resolve.

import UploadQueueHook from "./upload_queue_hook.js";

// Escrita na área de transferência. navigator.clipboard só existe em origem
// segura e a instalação canônica é http://taina.local, então o caminho
// moderno nem sempre está lá; sem ele, cai para o execCommand (deprecado,
// mas universal e não exige origem segura; precisa rodar no gesto do clique,
// o que os dois hooks garantem, o handler é síncrono).
const legacyCopy = (text) => {
  const el = document.createElement("textarea");
  el.value = text;
  // display:none faz o iOS se recusar a copiar: fixo, invisível, intocável.
  el.style.position = "fixed";
  el.style.opacity = "0";
  el.style.pointerEvents = "none";
  document.body.appendChild(el);
  el.focus();
  el.select();
  el.setSelectionRange(0, text.length); // iOS exige o range explícito
  let ok = false;
  try {
    ok = document.execCommand("copy");
  } catch {
    ok = false;
  }
  el.remove();
  return ok;
};

const writeClipboard = (text) => {
  if (navigator.clipboard?.writeText) {
    return navigator.clipboard.writeText(text).catch(() => {
      if (!legacyCopy(text)) throw new Error("clipboard unavailable");
    });
  }
  return new Promise((resolve, reject) =>
    legacyCopy(text) ? resolve() : reject(new Error("clipboard unavailable")),
  );
};

// Copia o atributo data-copy para a área de transferência e avisa o servidor
// (feedback "copiado!" fica por conta do LiveView).
const Clipboard = {
  mounted() {
    this.el.addEventListener("click", () => {
      const text = this.el.dataset.copy;
      if (!text) return;
      writeClipboard(text)
        .then(() => this.pushEvent("copied", {}))
        .catch(() => this.pushEvent("copy_failed", {}));
    });
  },
};

// Navegação do visualizador de fotos: setas/Esc no teclado, swipe no touch,
// zoom por toque duplo e arrasto quando ampliado.
function hasOpenOverlay(doc) {
  return Boolean(
    doc.querySelector(
      ".dialog, .sheet, .actions-menu__trigger[aria-expanded='true']",
    ),
  );
}

function clamp(value, min, max) {
  return Math.min(Math.max(value, min), max);
}

function clampPan(tx, ty, scale, imgWidth, imgHeight, stageWidth, stageHeight) {
  if (scale <= 1) return { x: 0, y: 0 };

  const maxX = Math.max(0, (imgWidth * scale - stageWidth) / 2);
  const maxY = Math.max(0, (imgHeight * scale - stageHeight) / 2);

  return { x: clamp(tx, -maxX, maxX), y: clamp(ty, -maxY, maxY) };
}

function classifySwipe(dx, dy, startX, viewportWidth, infoOpen) {
  // Gesto nascido na beira da tela é do navegador (voltar).
  if (startX < 24 || startX > viewportWidth - 24) return null;

  if (Math.abs(dx) > 48 && Math.abs(dx) > Math.abs(dy) * 1.2) {
    return dx > 0 ? "prev" : "next";
  }

  if (!infoOpen && dy > 72 && dy > Math.abs(dx) * 1.3) return "close";

  return null;
}

function lockSwipeAxis(dx, dy, startX, viewportWidth, infoOpen) {
  if (startX < 24 || startX > viewportWidth - 24) return null;
  if (Math.hypot(dx, dy) < 8) return null;

  if (Math.abs(dx) > Math.abs(dy) * 1.15) return "x";
  if (!infoOpen && dy > 0 && dy > Math.abs(dx) * 1.15) return "y";
  return null;
}

function swipeVisualOffset(axis, dx, dy, viewportWidth, viewportHeight, hasPrev, hasNext) {
  if (axis === "x") {
    const blocked = (dx > 0 && !hasPrev) || (dx < 0 && !hasNext);
    const factor = blocked ? 0.22 : 0.85;
    const limit = Math.max(viewportWidth * (blocked ? 0.14 : 0.45), 48);
    const x = clamp(dx * factor, -limit, limit);
    const progress = Math.min(Math.abs(x) / Math.max(viewportWidth * 0.5, 1), 1);
    return { x, y: 0, scale: 1 - progress * 0.02, opacity: 1 - progress * 0.18 };
  }

  if (axis === "y") {
    const y = clamp(dy, 0, Math.max(viewportHeight * 0.45, 120));
    const progress = Math.min(y / Math.max(viewportHeight * 0.35, 1), 1);
    return { x: 0, y, scale: 1 - progress * 0.12, opacity: 1 - progress * 0.42 };
  }

  return { x: 0, y: 0, scale: 1, opacity: 1 };
}

function isInteractiveTarget(target) {
  return Boolean(
    target?.closest?.(
      "button, a, video, input, select, textarea, .viewer__header, .viewer__dock, .viewer__drawer, .viewer__drawer-scrim, .viewer__nav, .dialog, .sheet",
    ),
  );
}

function isEditableElement(el) {
  return Boolean(
    el &&
      (el.tagName === "INPUT" ||
        el.tagName === "TEXTAREA" ||
        el.tagName === "SELECT" ||
        el.isContentEditable),
  );
}

const ViewerNav = {
  mounted() {
    this.scale = 1;
    this.panX = 0;
    this.panY = 0;
    this.dragging = false;
    this.justDragged = false;
    this.dragMoved = false;
    this.dragStartX = 0;
    this.dragStartY = 0;
    this.panOriginX = 0;
    this.panOriginY = 0;
    this.startX = null;
    this.startY = null;
    this.lastTapTime = 0;
    this.lastTouchTime = 0;
    this.tapTimer = null;
    this.rkey = this.el.dataset.rkey || null;
    this.swipeAxis = null;
    this.swipeActive = false;
    this.swipeResetTimer = null;

    // Foco entra no visualizador: sem isso o Tab caminha pela tela atrás do
    // diálogo (role="dialog" aria-modal="true").
    this.el.querySelector("#viewer-close")?.focus();
    this.centerActiveThumb(false);

    this.onKey = (e) => {
      if (hasOpenOverlay(document)) return;
      if (e.repeat) return;
      if (isEditableElement(document.activeElement)) return;

      if (e.key === "ArrowLeft") this.pushEvent("prev", {});
      if (e.key === "ArrowRight") this.pushEvent("next", {});

      if (
        (e.key === "i" || e.key === "I") &&
        !e.metaKey &&
        !e.ctrlKey &&
        !e.altKey &&
        this.el.querySelector("#viewer-info-toggle")
      ) {
        e.preventDefault();
        this.pushEvent("toggle_viewer_info", {});
      }

      if (e.key === "Escape") {
        if (this.el.classList.contains("viewer--info-open")) {
          this.pushEvent("close_viewer_info", {});
        } else {
          this.pushEvent("close", {});
        }
      }
    };
    window.addEventListener("keydown", this.onKey);

    this.onTouchStart = (e) => {
      clearTimeout(this.swipeResetTimer);
      this.swipeResetTimer = null;
      this.swipeAxis = null;
      this.swipeActive = false;

      if (
        hasOpenOverlay(document) ||
        e.touches.length !== 1 ||
        isInteractiveTarget(e.target)
      ) {
        return;
      }

      const touch = e.touches[0];
      this.startX = touch.clientX;
      this.startY = touch.clientY;

      if (this.scale > 1) {
        this.dragging = true;
        this.dragMoved = false;
        this.dragStartX = touch.clientX;
        this.dragStartY = touch.clientY;
        this.panOriginX = this.panX;
        this.panOriginY = this.panY;
        this.el.classList.add("viewer--dragging");
      }
    };
    this.el.addEventListener("touchstart", this.onTouchStart, {
      passive: true,
    });

    this.onTouchMove = (e) => {
      if (this.scale > 1 && this.dragging && e.touches.length === 1) {
        e.preventDefault();

        const touch = e.touches[0];
        const dx = touch.clientX - this.dragStartX;
        const dy = touch.clientY - this.dragStartY;

        if (Math.hypot(dx, dy) > 6) this.dragMoved = true;

        this.panTo(this.panOriginX + dx, this.panOriginY + dy);
        return;
      }

      if (
        this.scale === 1 &&
        e.touches.length === 1 &&
        this.startX !== null &&
        !hasOpenOverlay(document)
      ) {
        const touch = e.touches[0];
        const dx = touch.clientX - this.startX;
        const dy = touch.clientY - this.startY;
        const infoOpen = this.el.classList.contains("viewer--info-open");

        if (!this.swipeAxis) {
          this.swipeAxis = lockSwipeAxis(
            dx,
            dy,
            this.startX,
            window.innerWidth,
            infoOpen,
          );
        }

        if (this.swipeAxis) {
          e.preventDefault();

          if (!this.prefersReducedMotion()) {
            this.swipeActive = true;
            this.el.classList.add("viewer--swiping");

            const hasPrev = this.el.dataset.hasPrev !== "false";
            const hasNext = this.el.dataset.hasNext !== "false";

            this.applySwipeOffset(
              swipeVisualOffset(
                this.swipeAxis,
                dx,
                dy,
                window.innerWidth,
                window.innerHeight,
                hasPrev,
                hasNext,
              ),
            );
          }
        }
      }
    };
    this.el.addEventListener("touchmove", this.onTouchMove, {
      passive: false,
    });

    this.onTouchEnd = (e) => {
      const wasSwiping = this.swipeActive;

      this.el.classList.remove("viewer--swiping");

      if (this.dragging) {
        this.dragging = false;
        this.el.classList.remove("viewer--dragging");
      }

      if (this.startX === null || hasOpenOverlay(document)) {
        this.startX = null;
        this.startY = null;
        if (wasSwiping) this.resetSwipe();
        return;
      }

      const touch = e.changedTouches[0];
      const dx = touch.clientX - this.startX;
      const dy = touch.clientY - this.startY;
      const startX = this.startX;

      this.startX = null;
      this.startY = null;
      this.lastTouchTime = Date.now();

      if (this.scale === 1) {
        const infoOpen = this.el.classList.contains("viewer--info-open");
        const action = classifySwipe(
          dx,
          dy,
          startX,
          window.innerWidth,
          infoOpen,
        );

        if (action) {
          const blocked =
            (action === "prev" && this.el.dataset.hasPrev === "false") ||
            (action === "next" && this.el.dataset.hasNext === "false");

          if (blocked) {
            this.resetSwipe();
            this.dragMoved = false;
            return;
          }

          clearTimeout(this.tapTimer);
          this.tapTimer = null;
          this.lastTapTime = 0;
          this.pushEvent(action, {});

          if (this.swipeActive && !this.prefersReducedMotion()) {
            clearTimeout(this.swipeResetTimer);
            this.swipeResetTimer = setTimeout(() => this.resetSwipe(), 400);
          }

          this.dragMoved = false;
          return;
        }
      }

      if (wasSwiping) {
        this.resetSwipe();
        this.dragMoved = false;
        return;
      }

      if (
        !this.dragMoved &&
        Math.hypot(dx, dy) < 12 &&
        !isInteractiveTarget(e.target)
      ) {
        const now = Date.now();

        if (now - this.lastTapTime < 280) {
          clearTimeout(this.tapTimer);
          this.tapTimer = null;
          this.lastTapTime = 0;

          if (this.mediaEl()) this.toggleZoom();
        } else {
          this.lastTapTime = now;
          clearTimeout(this.tapTimer);
          this.tapTimer = setTimeout(() => {
            this.tapTimer = null;
            if (this.scale === 1) this.toggleChrome();
          }, 250);
        }
      }

      this.dragMoved = false;
    };
    this.el.addEventListener("touchend", this.onTouchEnd, { passive: true });

    this.onTouchCancel = () => {
      this.startX = null;
      this.startY = null;
      if (this.dragging) {
        this.dragging = false;
        this.el.classList.remove("viewer--dragging");
      }
      this.resetSwipe();
    };
    this.el.addEventListener("touchcancel", this.onTouchCancel, {
      passive: true,
    });

    this.onMouseDown = (e) => {
      if (
        this.scale > 1 &&
        e.button === 0 &&
        !isInteractiveTarget(e.target)
      ) {
        e.preventDefault();
        this.dragging = true;
        this.dragMoved = false;
        this.dragStartX = e.clientX;
        this.dragStartY = e.clientY;
        this.panOriginX = this.panX;
        this.panOriginY = this.panY;
        this.el.classList.add("viewer--dragging");
      }
    };
    this.el.addEventListener("mousedown", this.onMouseDown);

    this.onMouseMove = (e) => {
      if (this.dragging && this.scale > 1) {
        const dx = e.clientX - this.dragStartX;
        const dy = e.clientY - this.dragStartY;

        if (Math.hypot(dx, dy) > 4) this.dragMoved = true;

        this.panTo(this.panOriginX + dx, this.panOriginY + dy);
      }
    };
    window.addEventListener("mousemove", this.onMouseMove);

    this.onMouseUp = () => {
      if (this.dragging) {
        this.dragging = false;
        this.el.classList.remove("viewer--dragging");

        if (this.dragMoved) {
          this.justDragged = true;
          setTimeout(() => {
            this.justDragged = false;
          }, 50);
        }

        this.dragMoved = false;
      }
    };
    window.addEventListener("mouseup", this.onMouseUp);

    this.onClick = (e) => {
      if (
        Date.now() - this.lastTouchTime < 500 ||
        this.justDragged ||
        hasOpenOverlay(document) ||
        isInteractiveTarget(e.target)
      ) {
        return;
      }

      if (e.detail === 1 && this.scale === 1) {
        clearTimeout(this.tapTimer);
        this.tapTimer = setTimeout(() => {
          this.tapTimer = null;
          if (this.scale === 1) this.toggleChrome();
        }, 240);
      }
    };
    this.el.addEventListener("click", this.onClick);

    this.onDblClick = (e) => {
      if (
        Date.now() - this.lastTouchTime < 500 ||
        hasOpenOverlay(document) ||
        isInteractiveTarget(e.target)
      ) {
        return;
      }

      clearTimeout(this.tapTimer);
      this.tapTimer = null;

      if (this.mediaEl()) this.toggleZoom();
    };
    this.el.addEventListener("dblclick", this.onDblClick);
  },

  updated() {
    const nextRkey = this.el.dataset.rkey || null;

    if (nextRkey !== this.rkey) {
      this.rkey = nextRkey;
      this.resetSwipe();
      this.resetZoom();
      this.centerActiveThumb(true);
    } else if (this.scale > 1) {
      this.el.classList.add("viewer--zoomed");
      this.applyTransform();
    }

    if (this.el.classList.contains("viewer--info-open")) {
      this.el.classList.remove("viewer--chrome-hidden");
    }
  },

  destroyed() {
    clearTimeout(this.tapTimer);
    clearTimeout(this.swipeResetTimer);
    window.removeEventListener("keydown", this.onKey);
    window.removeEventListener("mousemove", this.onMouseMove);
    window.removeEventListener("mouseup", this.onMouseUp);
    this.el.removeEventListener("touchstart", this.onTouchStart);
    this.el.removeEventListener("touchmove", this.onTouchMove);
    this.el.removeEventListener("touchend", this.onTouchEnd);
    this.el.removeEventListener("touchcancel", this.onTouchCancel);
    this.el.removeEventListener("mousedown", this.onMouseDown);
    this.el.removeEventListener("click", this.onClick);
    this.el.removeEventListener("dblclick", this.onDblClick);
  },

  mediaEl() {
    return this.el.querySelector("img.viewer__media");
  },

  stageEl() {
    return this.el.querySelector(".viewer__stage");
  },

  slideEl() {
    return this.el.querySelector(".viewer__slide");
  },

  prefersReducedMotion() {
    return Boolean(
      window.matchMedia?.("(prefers-reduced-motion: reduce)").matches,
    );
  },

  applySwipeOffset({ x, y, scale, opacity }) {
    const slide = this.slideEl();
    if (!slide) return;

    slide.style.transform = `translate3d(${x}px, ${y}px, 0) scale(${scale})`;
    slide.style.opacity = String(opacity);
  },

  resetSwipe() {
    clearTimeout(this.swipeResetTimer);
    this.swipeResetTimer = null;
    this.swipeAxis = null;
    this.swipeActive = false;
    this.el.classList.remove("viewer--swiping");

    const slide = this.slideEl();
    if (!slide) return;

    slide.style.transform = "";
    slide.style.opacity = "";
  },

  panTo(tx, ty) {
    const img = this.mediaEl();
    const stage = this.stageEl();
    if (!img || !stage) return;

    const { x, y } = clampPan(
      tx,
      ty,
      this.scale,
      img.offsetWidth,
      img.offsetHeight,
      stage.clientWidth,
      stage.clientHeight,
    );

    this.panX = x;
    this.panY = y;
    this.applyTransform();
  },

  applyTransform() {
    const img = this.mediaEl();
    if (!img) return;

    img.style.transform =
      this.scale === 1
        ? ""
        : `translate3d(${this.panX}px, ${this.panY}px, 0) scale(${this.scale})`;
  },

  setChromeHidden(hidden) {
    if (
      hidden &&
      (this.el.classList.contains("viewer--info-open") ||
        hasOpenOverlay(document))
    ) {
      return;
    }

    this.el.classList.toggle("viewer--chrome-hidden", Boolean(hidden));
  },

  toggleChrome() {
    this.setChromeHidden(!this.el.classList.contains("viewer--chrome-hidden"));
  },

  toggleZoom() {
    if (!this.mediaEl()) return;

    if (this.scale === 1) {
      this.scale = 2;
      this.panX = 0;
      this.panY = 0;
      this.el.classList.add("viewer--zoomed");
      this.setChromeHidden(true);
      this.applyTransform();
    } else {
      this.resetZoom();
      this.setChromeHidden(false);
    }
  },

  resetZoom() {
    this.scale = 1;
    this.panX = 0;
    this.panY = 0;
    this.dragging = false;
    this.el.classList.remove("viewer--zoomed", "viewer--dragging");
    this.applyTransform();
  },

  centerActiveThumb(smooth) {
    const thumb = this.el.querySelector(
      "#viewer-filmstrip .viewer__thumb--active",
    );
    if (!thumb) return;

    const reduced = window.matchMedia?.(
      "(prefers-reduced-motion: reduce)",
    ).matches;

    thumb.scrollIntoView({
      inline: "center",
      block: "nearest",
      behavior: smooth && !reduced ? "smooth" : "auto",
    });
  },
};

// Troca progressiva: o `md` entra primeiro e o original substitui quando
// baixa. Só age quando o servidor mandou `data-full` (dentro do orçamento).
const FullSwap = {
  mounted() {
    this.preload();
  },
  updated() {
    this.preload();
  },
  preload() {
    const full = this.el.dataset.full;
    if (!full) return;
    const img = new Image();
    img.onload = () => {
      if (this.el.isConnected && this.el.dataset.full === full) this.el.src = full;
    };
    img.src = full;
  },
};

// Realce visual da dropzone durante o arrasto (o upload em si é o
// live_file_input com phx-drop-target).
const DragClass = {
  mounted() {
    // modificador BEM (`dropzone--drag`), não a classe legada is-dragover
    const toggle = (on) => this.el.classList.toggle("dropzone--drag", on);
    this.el.addEventListener("dragover", (e) => {
      e.preventDefault();
      toggle(true);
    });
    this.el.addEventListener("dragleave", (e) => {
      // Transição para um elemento interno da dropzone não é saída.
      if (this.el.contains(e.relatedTarget)) return;
      toggle(false);
    });
    this.el.addEventListener("drop", () => toggle(false));
  },
};

const VideoFallback = {
  mounted() {
    this.reported = false;
    this.report = () => {
      if (this.reported) return;
      this.reported = true;
       this.pushEvent("video_preview_unavailable", {});
    };

    this.el.addEventListener("error", this.report);
    const mime = this.el.dataset.videoMime;
    if (mime && this.el.canPlayType(mime) === "") queueMicrotask(this.report);
  },

  destroyed() {
    this.el.removeEventListener("error", this.report);
  },
};

// Web Share API (mobile): compartilha o link do convite pelo app que a
// comunidade já usa. Sem suporte (desktop), o LiveView esconde o botão? Não,
// degradamos copiando o link.
const Share = {
  mounted() {
    this.el.addEventListener("click", () => {
      const { title, url } = this.el.dataset;
      if (navigator.share) {
        navigator.share({ title, url }).catch((err) => {
          // AbortError: a pessoa cancelou o compartilhamento, nada a fazer.
          if (err?.name === "AbortError") return;
          // Outro erro cai no fallback de copiar o link.
          writeClipboard(url)
            .then(() => this.pushEvent("copied", {}))
             .catch(() => this.pushEvent("copy_failed", {}));
        });
      } else {
        writeClipboard(url)
          .then(() => this.pushEvent("copied", {}))
           .catch(() => this.pushEvent("copy_failed", {}));
      }
    });
  },
};

// Recomendacao de instalacao na tela inicial. O navegador diz o modo (evento
// nativo, iOS Safari ou menu generico) e o servidor decide se mostra o
// dialogo; o hook so escuta, mede e devolve eventos.
const PWA_DISMISSED_KEY = "taina:pwa-install-dismissed";

const isStandaloneMode = (win) =>
  Boolean(
    (win.matchMedia && win.matchMedia("(display-mode: standalone)").matches) ||
      win.navigator?.standalone === true,
  );

const detectInstallMode = (win) => {
  if (isStandaloneMode(win)) return "standalone";

  const ua = win.navigator?.userAgent || "";
  const touchPoints = win.navigator?.maxTouchPoints || 0;
  const ios =
    (/iPad|iPhone|iPod/.test(ua) ||
      (/Macintosh/.test(ua) && touchPoints > 1)) &&
    !/CriOS|FxiOS|EdgiOS|OPiOS/.test(ua);

  return ios ? "ios" : "browser";
};

const readPwaDismissed = () => {
  try {
    return window.localStorage.getItem(PWA_DISMISSED_KEY) === "1";
  } catch {
    return false;
  }
};

const writePwaDismissed = () => {
  try {
    window.localStorage.setItem(PWA_DISMISSED_KEY, "1");
    return true;
  } catch {
    return false;
  }
};

const PwaInstallPrompt = {
  mounted() {
    this.deferredPrompt = null;
    this.timer = null;
    this.announced = false;

    // Mesmo quando o aviso nao aparece, os eventos do servidor ficam
    // registrados: o gatilho de instalar e o de fechar nunca vazam.
    this.handleEvent("pwa_prompt_dismissed", () => {
      writePwaDismissed();
    });
    this.handleEvent("pwa_trigger_install", () => this.triggerInstall());

    if (isStandaloneMode(window) || readPwaDismissed()) return;

    this.onBeforeInstallPrompt = (e) => {
      e.preventDefault();
      this.deferredPrompt = e;
      this.clearFallbackTimer();
      this.announced = true;
      this.pushEvent("pwa_prompt_ready", { mode: "native" });
    };

    this.onAppInstalled = () => {
      writePwaDismissed();
      this.deferredPrompt = null;
      this.clearFallbackTimer();
      this.pushEvent("dismiss_pwa_prompt", {});
    };

    window.addEventListener("beforeinstallprompt", this.onBeforeInstallPrompt);
    window.addEventListener("appinstalled", this.onAppInstalled);

    // Chromium pode disparar beforeinstallprompt logo depois do mount: 600ms
    // de vantagem evita abrir o dialogo generico antes do nativo.
    this.timer = window.setTimeout(() => {
      this.timer = null;
      if (this.announced || isStandaloneMode(window) || readPwaDismissed()) {
        return;
      }
      this.announced = true;
      this.pushEvent("pwa_prompt_ready", { mode: detectInstallMode(window) });
    }, 600);
  },

  triggerInstall() {
    if (!this.deferredPrompt) {
      writePwaDismissed();
      this.pushEvent("dismiss_pwa_prompt", {});
      return;
    }

    const promptEvent = this.deferredPrompt;
    this.deferredPrompt = null;

    Promise.resolve(promptEvent.prompt())
      .then(() => promptEvent.userChoice)
      .catch(() => null)
      .finally(() => {
        writePwaDismissed();
        this.pushEvent("dismiss_pwa_prompt", {});
      });
  },

  clearFallbackTimer() {
    if (this.timer) {
      window.clearTimeout(this.timer);
      this.timer = null;
    }
  },

  destroyed() {
    this.clearFallbackTimer();
    if (this.onBeforeInstallPrompt) {
      window.removeEventListener(
        "beforeinstallprompt",
        this.onBeforeInstallPrompt,
      );
    }
    if (this.onAppInstalled) {
      window.removeEventListener("appinstalled", this.onAppInstalled);
    }
  },
};

// Arrastar-e-soltar no navegador de arquivos: arrasta itens com [data-drag-id]
// e solta sobre pastas (ou o "Início") marcadas com [data-drop-folder].
// Delegação de eventos no container, um hook só cobre a lista inteira.
const DnD = {
  mounted() {
    let dragged = null;
    const clearDragState = () => {
      dragged = null;
      this.el
        .querySelectorAll(".is-drop")
        .forEach((el) => el.classList.remove("is-drop"));
    };

    this.el.addEventListener("dragstart", (e) => {
      const item = e.target.closest("[data-drag-id]");
      if (!item) return;
      dragged = { id: item.dataset.dragId, kind: item.dataset.dragKind };
      e.dataTransfer.effectAllowed = "move";
    });

    this.el.addEventListener("dragover", (e) => {
      // Arquivo vindo do sistema operacional (não é um item nosso): só evita
      // que o navegador navegue para o arquivo e derrube o LiveView.
      if (!dragged) return e.preventDefault();
      const drop = e.target.closest("[data-drop-folder]");
      if (!drop || drop.dataset.dropFolder === dragged.id) return;
      e.preventDefault();
      drop.classList.add("is-drop");
    });

    this.el.addEventListener("dragleave", (e) => {
      const drop = e.target.closest("[data-drop-folder]");
      if (drop) drop.classList.remove("is-drop");
    });

    this.el.addEventListener("drop", (e) => {
      // Mesmo caso do dragover: arquivo do SO não vira navegação.
      if (!dragged) {
        e.preventDefault();
        return;
      }
      const drop = e.target.closest("[data-drop-folder]");
      if (!drop) return clearDragState();
      e.preventDefault();
      drop.classList.remove("is-drop");
      const target = drop.dataset.dropFolder;
      if (target !== dragged.id) {
         this.pushEvent("move_item", { id: dragged.id, kind: dragged.kind, target });
      }
      clearDragState();
    });

    this.el.addEventListener("dragend", () => clearDragState());
  },
};

// Auto-fecha o flash pelo evento LiveView, sem simular clique ou alterar
// estilos inline. O countdown pausa com hover/foco e retoma com o tempo que
// faltava (com piso de 1200ms). Sai com a classe flash--leaving para a
// transicao CSS e so entao pede ao servidor para limpar o aviso.
const FLASH_LEAVE_MS = 180;
const FLASH_MIN_RESUME_MS = 1200;

const FlashAutoDismiss = {
  mounted() {
    this.onMouseEnter = () => this.pause();
    this.onMouseLeave = () => this.resume();
    this.onFocusIn = () => this.pause();
    this.onFocusOut = (event) => {
      const next = event.relatedTarget;
      if (!next || !this.el.contains(next)) this.resume();
    };

    this.el.addEventListener("mouseenter", this.onMouseEnter);
    this.el.addEventListener("mouseleave", this.onMouseLeave);
    this.el.addEventListener("focusin", this.onFocusIn);
    this.el.addEventListener("focusout", this.onFocusOut);

    this.arm();
  },
  updated() {
    // O LiveView reusa o mesmo elemento entre avisos (o id e fixo), entao o
    // countdown anterior precisa ser descartado e re-armado por inteiro.
    if (this.el.textContent === this.lastText) return;
    this.arm();
  },
  destroyed() {
    this.clear();
    this.el.removeEventListener("mouseenter", this.onMouseEnter);
    this.el.removeEventListener("mouseleave", this.onMouseLeave);
    this.el.removeEventListener("focusin", this.onFocusIn);
    this.el.removeEventListener("focusout", this.onFocusOut);
  },
  timeout() {
    return Number(this.el.dataset.timeout) || 4000;
  },
  clear() {
    clearTimeout(this.timer);
    clearTimeout(this.leaveTimer);
    this.timer = null;
    this.leaveTimer = null;
    this.remaining = null;
    this.startedAt = null;
    this.paused = false;
    this.leaving = false;
  },
  arm() {
    this.clear();
    this.lastText = this.el.textContent;
    this.el.classList.remove("flash--leaving");
    this.remaining = this.timeout();
    this.start();
  },
  start() {
    this.startedAt = Date.now();
    this.timer = setTimeout(() => this.leave(), this.remaining);
  },
  pause() {
    if (this.leaving || this.paused || !this.timer) return;
    clearTimeout(this.timer);
    this.timer = null;
    this.paused = true;
    this.remaining = Math.max(0, this.remaining - (Date.now() - this.startedAt));
  },
  resume() {
    if (this.leaving || !this.paused || !this.el.isConnected) return;
    this.paused = false;
    this.remaining = Math.max(this.remaining, FLASH_MIN_RESUME_MS);
    this.start();
  },
  leave() {
    if (this.leaving) return;
    this.timer = null;
    this.leaving = true;
    this.el.classList.add("flash--leaving");
    const reduced = window.matchMedia?.("(prefers-reduced-motion: reduce)")?.matches;
    this.leaveTimer = setTimeout(
      () => this.pushEvent("lv:clear-flash", { key: this.el.dataset.kind }),
      reduced ? 0 : FLASH_LEAVE_MS,
    );
  },
};

// Armadilha de foco do modal: Tab circula só entre os controles do diálogo e
// o gatilho que abriu o modal recebe o foco de volta quando ele sai da árvore.
// O painel pode ser .dialog__panel, .sheet__panel ou o .modal legado
// (deprecated, até a W4.1).
const ModalTrap = {
  mounted() {
    this.trigger = document.activeElement;
    const modal = this.el.querySelector(
      ".modal, .dialog__panel, .sheet__panel, .actions-menu__panel",
    );
    const focusables = modal
      ? modal.querySelectorAll(
          "a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex='-1'])",
        )
      : [];
    if (focusables.length > 0) focusables[0].focus();
    else modal?.focus();
    this.onKey = (e) => {
      if (e.key !== "Tab" || focusables.length === 0) return;
      const first = focusables[0];
      const last = focusables[focusables.length - 1];
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault();
        first.focus();
      }
    };
    this.el.addEventListener("keydown", this.onKey);
  },
  destroyed() {
    this.el.removeEventListener("keydown", this.onKey);
    if (this.trigger?.isConnected) this.trigger.focus();
  },
};

// Mostrar/ocultar senha: alterna o type do input alvo entre "password" e
// "text". Estado no próprio botão (aria-pressed + rótulo vindo dos
// data-attrs, que chegam traduzidos do servidor). Puro cliente: a senha não
// sai da tela e não há nada a decidir no servidor.
const PasswordToggle = {
  mounted() {
    this.input = document.getElementById(this.el.dataset.target);
    this.sync = () => {
      if (!this.input) return;
      const shown = this.input.type === "text";
      this.el.setAttribute("aria-pressed", String(shown));
      this.el.setAttribute(
        "aria-label",
        shown ? this.el.dataset.labelHide : this.el.dataset.labelShow,
      );

      const label = this.el.querySelector(".field__toggle-label");
      if (label) label.textContent = shown ? this.el.dataset.textHide : this.el.dataset.textShow;
    };
    this.el.addEventListener("click", () => {
      if (!this.input) return;
      this.input.type = this.input.type === "password" ? "text" : "password";
      this.sync();
    });
    this.sync();
  },
  updated() {
    // O patch do LiveView pode restaurar type="password" (o atributo vem do
    // servidor, no validate do wizard): re-sincroniza o botão com o estado
    // real do input. O input volta a existir junto, mas re-resolve o alvo
    // caso o patch o tenha trocado.
    this.input = document.getElementById(this.el.dataset.target) || this.input;
    this.sync();
  },
};

export default {
  Clipboard,
  ViewerNav,
  FullSwap,
  DragClass,
  UploadQueueHook,
  VideoFallback,
  Share,
  PwaInstallPrompt,
  FlashAutoDismiss,
  DnD,
  ModalTrap,
  PasswordToggle,
};
