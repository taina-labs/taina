import {
  activatePending,
  cancelItem,
  clearFailed,
  createUploadQueue,
  dismissFailed,
  enqueueFiles,
  queueSnapshot,
  settleActive,
  updateProgress,
} from "./upload_queue.js";

const networkError = {
  status: "failed",
  code: "network_error",
  message: "Falha de conexão durante o envio. Tente novamente.",
  detail: "Conexao interrompida antes da resposta do servidor.",
};
const timeoutError = {
  status: "failed",
  code: "request_timeout",
  message: "O envio demorou demais e expirou. Tente novamente.",
  detail: "Tempo limite excedido aguardando resposta do servidor.",
};
const fallbackUploadError = "Não foi possível enviar este arquivo. Tente novamente.";
const progressInterval = 150;

function positiveInteger(value, fallback = 0) {
  const number = Number(value);
  return Number.isInteger(number) && number > 0 ? number : fallback;
}

function textOrNull(value) {
  return typeof value === "string" && value.length > 0 ? value : null;
}

function httpStatus(xhr) {
  return Number.isInteger(xhr.status) && xhr.status > 0 ? xhr.status : null;
}

function responseRequestId(xhr, payload) {
  const payloadId = textOrNull(payload?.request_id);
  if (payloadId) return payloadId;

  try {
    return textOrNull(xhr.getResponseHeader?.("x-request-id"));
  } catch {
    return null;
  }
}

function parsePayload(xhr) {
  let payload = null;

  try {
    payload = JSON.parse(xhr.responseText || "");
  } catch {
    payload = null;
  }

  return payload && typeof payload === "object" ? payload : null;
}

function diagnosticHint(status, code) {
  const hints = {
    storage_quota_exceeded: "Limite de armazenamento da comunidade atingido.",
    blob_too_large: "Arquivo maior que o limite configurado por arquivo.",
    empty_file: "Tamanho recebido igual a 0 bytes.",
    missing_file: "Campo file ausente na requisicao multipart.",
    invalid_filename: "Nome do arquivo rejeitado na validacao.",
    invalid_relative_path: "Caminho relativo rejeitado na validacao.",
    invalid_size: "Tamanho informado nao bate com o arquivo recebido.",
    owner_inactive: "Conta desativada no momento do envio.",
    database_busy: "Banco ocupado ou indisponivel durante o registro (database_error).",
    enqueue_failed:
      "Falha ao enfileirar o processamento no servidor (enqueue_failed).",
    staging_failed: "Falha de gravacao na area temporaria do disco (staging_failed).",
    network_error: "Conexao interrompida antes da resposta do servidor.",
  };

  if (hints[code]) return hints[code];
  return status
    ? `Resposta HTTP ${status} sem detalhe do servidor.`
    : "Resposta do servidor sem detalhe.";
}

function failedOutcome({ code, message, detail, status, requestId }) {
  return {
    status: "failed",
    code,
    message,
    detail,
    http_status: status,
    request_id: requestId,
  };
}

function responseError(xhr) {
  const status = httpStatus(xhr);
  const payload = parsePayload(xhr);
  const requestId = responseRequestId(xhr, payload);

  if (payload) {
    const code = textOrNull(payload.code) ?? "upload_failed";
    const message = textOrNull(payload.message) ?? fallbackUploadError;
    const detail = textOrNull(payload.detail) ?? diagnosticHint(status, code);

    return failedOutcome({ code, message, detail, status, requestId });
  }

  if (status === 413) {
    return failedOutcome({
      code: "blob_too_large",
      message: "Este arquivo passou do tamanho máximo permitido.",
      detail: "Servidor ou proxy recusou o tamanho do envio (HTTP 413).",
      status,
      requestId,
    });
  }

  if (status === 401 || status === 403) {
    return failedOutcome({
      code: "not_authenticated",
      message: "Sessão encerrada. Entre novamente para enviar arquivos.",
      detail: `Resposta HTTP ${status} sem autenticacao valida.`,
      status,
      requestId,
    });
  }

  if (status === 500 || status === 502 || status === 503 || status === 504) {
    return failedOutcome({
      code: "server_unavailable",
      message: "O servidor nao conseguiu concluir o recebimento agora. Tente novamente.",
      detail: `Resposta inesperada do servidor (HTTP ${status}).`,
      status,
      requestId,
    });
  }

  return failedOutcome({
    code: "upload_failed",
    message: fallbackUploadError,
    detail: diagnosticHint(status, "upload_failed"),
    status,
    requestId,
  });
}

export function createUploadQueueHook({
  createXhr = () => new XMLHttpRequest(),
  now = () => Date.now(),
} = {}) {
  return {
    mounted() {
      const maxConcurrent = positiveInteger(this.el.dataset.maxConcurrent, 3);
      this.queue = createUploadQueue({ maxConcurrent });
      this.uploadUrl = this.el.dataset.uploadUrl || "/uploads";
      this.folderRkey = this.el.dataset.folderRkey || "";
      this.maxFileSize = positiveInteger(this.el.dataset.maxFileSize, 0);
      this.xhrs = new Map();
      this._destroyed = false;
      this._progressTimer = null;
      this._lastProgressPushAt = Number.NEGATIVE_INFINITY;
      this.dropzone = this.el.querySelector("[data-upload-dropzone]");

      this.onChange = (event) => {
        const input = event.target;
        if (!input?.matches?.('input[type="file"][data-upload-queue-input]')) return;

        const files = Array.from(input.files || []);
        this.queueFiles(files);
        input.value = "";
      };
      this.el.addEventListener("change", this.onChange);

      if (this.dropzone) {
        this.onDragEnter = (event) => this.setDragging(event, true);
        this.onDragOver = (event) => this.setDragging(event, true);
        this.onDragLeave = (event) => {
          if (this.dropzone.contains(event.relatedTarget)) return;
          this.setDragging(event, false);
        };
        this.onDrop = (event) => {
          event.preventDefault();
          this.dropzone.classList.remove("dropzone--drag");
          this.queueFiles(Array.from(event.dataTransfer?.files || []));
        };

        this.dropzone.addEventListener("dragenter", this.onDragEnter);
        this.dropzone.addEventListener("dragover", this.onDragOver);
        this.dropzone.addEventListener("dragleave", this.onDragLeave);
        this.dropzone.addEventListener("drop", this.onDrop);
      }

      this.cancelHandleRef = this.handleEvent("upload_queue_cancel", ({ id }) => {
        this.cancelQueueItem(id);
      });
      this.dismissHandleRef = this.handleEvent(
        "upload_queue_dismiss_failed",
        ({ id }) => {
          this.queue = dismissFailed(this.queue, id);
          this.pushState();
        },
      );
      this.clearHandleRef = this.handleEvent("upload_queue_clear_failed", () => {
        this.queue = clearFailed(this.queue);
        this.pushState();
      });
      this.visibilityHandleRef = this.handleEvent(
        "upload_manager_visibility",
        (payload) => {
          if (Object.hasOwn(payload, "folder_rkey")) {
            this.folderRkey = payload.folder_rkey || "";
          }
        },
      );
    },

    reconnected() {
      this.pushState();
    },

    destroyed() {
      this._destroyed = true;
      clearTimeout(this._progressTimer);
      this._progressTimer = null;

      this.el.removeEventListener("change", this.onChange);
      if (this.dropzone) {
        this.dropzone.removeEventListener("dragenter", this.onDragEnter);
        this.dropzone.removeEventListener("dragover", this.onDragOver);
        this.dropzone.removeEventListener("dragleave", this.onDragLeave);
        this.dropzone.removeEventListener("drop", this.onDrop);
        this.dropzone.classList.remove("dropzone--drag");
      }

      this.removeHandleEvent(this.cancelHandleRef);
      this.removeHandleEvent(this.dismissHandleRef);
      this.removeHandleEvent(this.clearHandleRef);
      this.removeHandleEvent(this.visibilityHandleRef);

      for (const xhr of this.xhrs.values()) {
        try {
          xhr.abort();
        } catch {
          continue;
        }
      }
      this.xhrs.clear();
    },

    setDragging(event, dragging) {
      event.preventDefault();
      this.dropzone.classList.toggle("dropzone--drag", dragging);
    },

    queueFiles(files) {
      if (files.length === 0 || this._destroyed) return;

      const entries = files.map((file) => ({
        file,
        name: file.name,
        size: file.size,
        folderRkey: this.folderRkey,
        relativePath: file.webkitRelativePath || "",
      }));

      this.queue = enqueueFiles(this.queue, entries);
      this.startAvailable();
      this.pushState();
    },

    startAvailable() {
      while (!this._destroyed) {
        const transition = activatePending(this.queue);
        this.queue = transition.queue;
        if (transition.started.length === 0) return;

        let slotReleased = false;
        for (const item of transition.started) {
          if (this.maxFileSize > 0 && item.size > this.maxFileSize) {
            this.queue = settleActive(this.queue, item.id, {
              status: "failed",
              code: "blob_too_large",
              message: "Este arquivo passou do tamanho máximo permitido.",
              detail: "Arquivo excede o limite configurado no navegador.",
            });
            slotReleased = true;
            continue;
          }

          try {
            this.startUpload(item);
          } catch {
            this.queue = settleActive(this.queue, item.id, networkError);
            slotReleased = true;
          }
        }

        if (!slotReleased) return;
      }
    },

    startUpload(item) {
      const xhr = createXhr();
      const formData = new FormData();
      const relativePath = item.relativePath || item.file.webkitRelativePath || "";

      formData.append("file", item.file, item.name);
      if (item.folderRkey) formData.append("folder_rkey", item.folderRkey);
      if (relativePath) formData.append("relative_path", relativePath);

      xhr.open("POST", this.uploadUrl);
      const csrfToken = globalThis.document
        ?.querySelector("meta[name='csrf-token']")
        ?.getAttribute("content");
      if (csrfToken) xhr.setRequestHeader("x-csrf-token", csrfToken);
      xhr.setRequestHeader("accept", "application/json");

      this.xhrs.set(item.id, xhr);
      xhr.upload.onprogress = (event) => {
        if (this._destroyed || !this.queue.active.some(({ id }) => id === item.id)) {
          return;
        }

        const total = event.total > 0 ? event.total : item.size;
        this.queue = updateProgress(this.queue, item.id, event.loaded, total);
        this.scheduleProgressPush();
      };
      xhr.onload = () => {
        const outcome =
          xhr.status >= 200 && xhr.status < 300
            ? { status: "complete" }
            : responseError(xhr);
        this.finishUpload(item.id, xhr, outcome);
      };
      xhr.onerror = () => this.finishUpload(item.id, xhr, networkError);
      xhr.ontimeout = () => this.finishUpload(item.id, xhr, timeoutError);
      xhr.onabort = () =>
        this.finishUpload(item.id, xhr, { status: "cancelled" });

      try {
        xhr.send(formData);
      } catch (error) {
        if (this.xhrs.get(item.id) === xhr) this.xhrs.delete(item.id);
        throw error;
      }
    },

    finishUpload(id, xhr, outcome) {
      if (this._destroyed || this.xhrs.get(id) !== xhr) return;

      this.xhrs.delete(id);
      clearTimeout(this._progressTimer);
      this._progressTimer = null;
      this.queue = settleActive(this.queue, id, outcome);
      this.startAvailable();
      this.pushState();
    },

    scheduleProgressPush() {
      if (this._destroyed) return;

      const currentTime = now();
      const elapsed = currentTime - this._lastProgressPushAt;
      if (elapsed >= progressInterval) {
        this._lastProgressPushAt = currentTime;
        this.pushState();
        return;
      }

      if (this._progressTimer !== null) return;
      this._progressTimer = setTimeout(() => {
        this._progressTimer = null;
        if (this._destroyed) return;
        this._lastProgressPushAt = now();
        this.pushState();
      }, Math.max(0, progressInterval - elapsed));
    },

    pushState() {
      if (this._destroyed) return;

      try {
        const result = this.pushEvent("upload_queue_state", queueSnapshot(this.queue));
        result?.catch?.(() => {});
      } catch {
        return;
      }
    },

    cancelQueueItem(id) {
      if (!id || this._destroyed) return;

      const transition = cancelItem(this.queue, id);
      if (transition.queue === this.queue) return;

      this.queue = transition.queue;
      if (transition.abortedActiveId) {
        const xhr = this.xhrs.get(transition.abortedActiveId);
        if (xhr) {
          try {
            xhr.abort();
          } catch {
            this.xhrs.delete(transition.abortedActiveId);
          }
        }
      }

      this.startAvailable();
      this.pushState();
    },
  };
}

export default createUploadQueueHook();
