import assert from "node:assert/strict";
import test from "node:test";
import { File } from "node:buffer";

import { createUploadQueueHook } from "./upload_queue_hook.js";

class FakeClassList {
  constructor() {
    this.values = new Set();
  }

  add(value) {
    this.values.add(value);
  }

  remove(value) {
    this.values.delete(value);
  }

  toggle(value, force) {
    if (force) this.values.add(value);
    else this.values.delete(value);
    return Boolean(force);
  }

  contains(value) {
    return this.values.has(value);
  }
}

class FakeTarget {
  constructor() {
    this.listeners = new Map();
  }

  addEventListener(name, callback) {
    const callbacks = this.listeners.get(name) || new Set();
    callbacks.add(callback);
    this.listeners.set(name, callbacks);
  }

  removeEventListener(name, callback) {
    this.listeners.get(name)?.delete(callback);
  }

  dispatch(name, event) {
    for (const callback of this.listeners.get(name) || []) callback(event);
  }
}

class FakeInput extends FakeTarget {
  constructor(files = []) {
    super();
    this.type = "file";
    this.dataset = { uploadQueueInput: "files" };
    this.files = files;
    this.value = "selected";
  }

  matches(selector) {
    return selector === 'input[type="file"][data-upload-queue-input]';
  }
}

class FakeDropzone extends FakeTarget {
  constructor() {
    super();
    this.classList = new FakeClassList();
    this.contains = () => false;
  }
}

class FakeRoot extends FakeTarget {
  constructor({ maxConcurrent = "3", maxFileSize = "", folderRkey = "folder-1" } = {}) {
    super();
    this.dataset = {
      uploadUrl: "/uploads",
      maxConcurrent,
      maxFileSize,
      folderRkey,
    };
    this.input = new FakeInput();
    this.dropzone = new FakeDropzone();
  }

  querySelector(selector) {
    return selector === "[data-upload-dropzone]" ? this.dropzone : null;
  }
}

class FakeXhr {
  constructor() {
    this.upload = {};
    this.headers = new Map();
    this.responseHeaders = new Map();
    this.status = 0;
    this.responseText = "";
    this.abortCalls = 0;
  }

  open(method, url) {
    this.method = method;
    this.url = url;
  }

  setRequestHeader(name, value) {
    this.headers.set(name, value);
  }

  setResponseHeader(name, value) {
    this.responseHeaders.set(name.toLowerCase(), value);
  }

  getResponseHeader(name) {
    return this.responseHeaders.get(name.toLowerCase()) ?? null;
  }

  send(formData) {
    this.formData = formData;
  }

  abort() {
    this.abortCalls += 1;
    this.onabort?.();
  }

  progress(loaded, total) {
    this.upload.onprogress?.({ loaded, total, lengthComputable: true });
  }

  load(status, body = "") {
    this.status = status;
    this.responseText = body;
    this.onload?.();
  }

  failNetwork() {
    this.onerror?.();
  }

  timeout() {
    this.ontimeout?.();
  }
}

function selectedFile(name, { size = 10, relativePath = "" } = {}) {
  const selected = new File(["x".repeat(size)], name);
  if (relativePath) {
    Object.defineProperty(selected, "webkitRelativePath", { value: relativePath });
  }
  return selected;
}

function setup({
  maxConcurrent = "3",
  maxFileSize = "",
  folderRkey = "folder-1",
  clock = () => 1000,
} = {}) {
  const root = new FakeRoot({ maxConcurrent, maxFileSize, folderRkey });
  const xhrs = [];
  const states = [];
  const handlers = new Map();
  const removedHandlers = [];
  const hook = {
    ...createUploadQueueHook({
      createXhr: () => {
        const xhr = new FakeXhr();
        xhrs.push(xhr);
        return xhr;
      },
      now: clock,
    }),
    el: root,
    pushEvent(name, payload) {
      if (name === "upload_queue_state") states.push(payload);
      return Promise.resolve();
    },
    handleEvent(name, callback) {
      handlers.set(name, callback);
      return name;
    },
    removeHandleEvent(ref) {
      removedHandlers.push(ref);
      handlers.delete(ref);
    },
  };

  hook.mounted();
  return { hook, root, xhrs, states, handlers, removedHandlers };
}

function choose(root, files) {
  root.input.files = files;
  root.dispatch("change", { target: root.input });
}

function activeId(state, index = 0) {
  return state.active[index]?.id;
}

test("native input changes enqueue files and reset the input value", () => {
  const { root, xhrs, states } = setup({ maxConcurrent: "1" });
  choose(root, [selectedFile("first.txt"), selectedFile("second.txt")]);

  assert.equal(root.input.value, "");
  assert.equal(xhrs.length, 1);
  assert.equal(xhrs[0].method, "POST");
  assert.equal(xhrs[0].url, "/uploads");
  assert.deepEqual(states.at(-1).pending, [
    { id: "upload-2", name: "second.txt", size: 10 },
  ]);
});

test("XHR sends file, folder, relative path, CSRF and accept headers", () => {
  const originalDocument = globalThis.document;
  globalThis.document = {
    querySelector(selector) {
      assert.equal(selector, "meta[name='csrf-token']");
      return { getAttribute: () => "csrf-value" };
    },
  };

  try {
    const { root, xhrs } = setup();
    const file = selectedFile("photo.jpg", {
      size: 8,
      relativePath: "trip/day/photo.jpg",
    });
    choose(root, [file]);

    const xhr = xhrs[0];
    assert.equal(xhr.headers.get("x-csrf-token"), "csrf-value");
    assert.equal(xhr.headers.get("accept"), "application/json");
    assert.equal(xhr.formData.get("file").name, "photo.jpg");
    assert.equal(xhr.formData.get("folder_rkey"), "folder-1");
    assert.equal(xhr.formData.get("relative_path"), "trip/day/photo.jpg");
  } finally {
    if (originalDocument === undefined) delete globalThis.document;
    else globalThis.document = originalDocument;
  }
});

test("progress is pushed immediately then throttled to a trailing update", async () => {
  let clock = 1000;
  const { root, xhrs, states } = setup({ clock: () => clock });
  choose(root, [selectedFile("first.txt", { size: 100 })]);

  xhrs[0].progress(10, 100);
  assert.equal(states.length, 2);
  assert.equal(states.at(-1).active[0].percent, 10);

  clock = 1010;
  xhrs[0].progress(25, 100);
  assert.equal(states.length, 2);
  await new Promise((resolve) => setTimeout(resolve, 170));

  assert.equal(states.length, 3);
  assert.equal(states.at(-1).active[0].percent, 25);
});

test("202 completion starts the next queued upload", () => {
  const { root, xhrs, states } = setup({ maxConcurrent: "1" });
  choose(root, [selectedFile("one.txt"), selectedFile("two.txt")]);

  xhrs[0].load(202, '{"upload":{"state":"queued"}}');
  assert.equal(xhrs.length, 2);
  assert.equal(xhrs[1].formData.get("file").name, "two.txt");
  assert.equal(activeId(states.at(-1)), "upload-2");
  assert.deepEqual(states.at(-1).pending, []);
});

test("413 storage quota failures set quota_error in the snapshot", () => {
  const { root, xhrs, states } = setup();
  choose(root, [selectedFile("large.bin")]);
  xhrs[0].load(
    413,
    JSON.stringify({
      code: "storage_quota_exceeded",
      message: "O espaço da comunidade acabou.",
    }),
  );

  assert.equal(states.at(-1).quota_error, true);
  assert.deepEqual(states.at(-1).failed, [
    {
      id: "upload-1",
      name: "large.bin",
      code: "storage_quota_exceeded",
      message: "O espaço da comunidade acabou.",
      http_status: 413,
      detail: "Limite de armazenamento da comunidade atingido.",
    },
  ]);
});

test("network and timeout failures report distinct actionable errors", () => {
  const cases = [
    {
      fail: "failNetwork",
      expected: {
        code: "network_error",
        message: "Falha de conexão durante o envio. Tente novamente.",
        detail: "Conexao interrompida antes da resposta do servidor.",
      },
    },
    {
      fail: "timeout",
      expected: {
        code: "request_timeout",
        message: "O envio demorou demais e expirou. Tente novamente.",
        detail: "Tempo limite excedido aguardando resposta do servidor.",
      },
    },
  ];

  for (const { fail, expected } of cases) {
    const { root, xhrs, states } = setup();
    choose(root, [selectedFile("offline.txt")]);
    xhrs[0][fail]();

    assert.deepEqual(states.at(-1).failed[0], {
      id: "upload-1",
      name: "offline.txt",
      ...expected,
    });
  }
});

test("JSON failures preserve server detail, HTTP status and request id", () => {
  const { root, xhrs, states } = setup();
  choose(root, [selectedFile("busy.txt")]);
  xhrs[0].load(
    503,
    JSON.stringify({
      code: "database_busy",
      message: "O servidor estava ocupado ao registrar o envio. Tente novamente.",
      detail: "Banco ocupado ou indisponivel durante o registro (database_error).",
      request_id: "req-json-1",
    }),
  );

  assert.deepEqual(states.at(-1).failed[0], {
    id: "upload-1",
    name: "busy.txt",
    code: "database_busy",
    message: "O servidor estava ocupado ao registrar o envio. Tente novamente.",
    http_status: 503,
    detail: "Banco ocupado ou indisponivel durante o registro (database_error).",
    request_id: "req-json-1",
  });
});

test("request id falls back to the response header for non-JSON errors", () => {
  const { root, xhrs, states } = setup();
  choose(root, [selectedFile("gateway.txt")]);
  xhrs[0].setResponseHeader("x-request-id", "req-header-1");
  xhrs[0].load(500, "<html><body>Internal Server Error</body></html>");

  assert.deepEqual(states.at(-1).failed[0], {
    id: "upload-1",
    name: "gateway.txt",
    code: "server_unavailable",
    message:
      "O servidor nao conseguiu concluir o recebimento agora. Tente novamente.",
    http_status: 500,
    detail: "Resposta inesperada do servidor (HTTP 500).",
    request_id: "req-header-1",
  });
});

test("413 without JSON reports a proxy size rejection", () => {
  const { root, xhrs, states } = setup();
  choose(root, [selectedFile("huge.bin")]);
  xhrs[0].load(413, "<html><body>Payload Too Large</body></html>");

  assert.deepEqual(states.at(-1).failed[0], {
    id: "upload-1",
    name: "huge.bin",
    code: "blob_too_large",
    message: "Este arquivo passou do tamanho máximo permitido.",
    http_status: 413,
    detail: "Servidor ou proxy recusou o tamanho do envio (HTTP 413).",
  });
});

test("401 and 403 without JSON report an ended session", () => {
  for (const status of [401, 403]) {
    const { root, xhrs, states } = setup();
    choose(root, [selectedFile("expired.txt")]);
    xhrs[0].load(status, "<html><body>Unauthorized</body></html>");

    assert.deepEqual(states.at(-1).failed[0], {
      id: "upload-1",
      name: "expired.txt",
      code: "not_authenticated",
      message: "Sessão encerrada. Entre novamente para enviar arquivos.",
      http_status: status,
      detail: `Resposta HTTP ${status} sem autenticacao valida.`,
    });
  }
});

test("upload_queue_cancel aborts an active XHR and updates state", () => {
  const { root, xhrs, states, handlers } = setup();
  choose(root, [selectedFile("cancel.txt")]);

  handlers.get("upload_queue_cancel")({ id: "upload-1" });
  assert.equal(xhrs[0].abortCalls, 1);
  assert.deepEqual(states.at(-1).active, []);
  assert.deepEqual(states.at(-1).pending, []);
});

test("reconnected resends current state without aborting active XHRs", () => {
  const { root, xhrs, states, hook } = setup();
  choose(root, [selectedFile("running.txt")]);
  const before = states.length;

  hook.reconnected();

  assert.equal(xhrs[0].abortCalls, 0);
  assert.equal(states.length, before + 1);
  assert.equal(activeId(states.at(-1)), "upload-1");
});

test("visibility changes future folder destinations without aborting active requests", () => {
  const { root, xhrs, handlers } = setup();
  choose(root, [selectedFile("current.txt")]);

  handlers.get("upload_manager_visibility")({
    visible: false,
    folder_rkey: "folder-2",
  });
  assert.equal(xhrs[0].abortCalls, 0);

  choose(root, [selectedFile("next.txt")]);
  assert.equal(xhrs[1].formData.get("folder_rkey"), "folder-2");
});

test("dropzone events highlight during drag and enqueue dropped files", () => {
  const { root, xhrs } = setup();
  const zone = root.dropzone;
  let prevented = 0;

  zone.dispatch("dragenter", { preventDefault: () => (prevented += 1) });
  assert.equal(zone.classList.contains("dropzone--drag"), true);
  zone.dispatch("dragover", { preventDefault: () => (prevented += 1) });
  assert.equal(prevented, 2);

  zone.dispatch("drop", {
    preventDefault: () => (prevented += 1),
    dataTransfer: { files: [selectedFile("dropped.txt")] },
  });
  assert.equal(zone.classList.contains("dropzone--drag"), false);
  assert.equal(xhrs.length, 1);
  assert.equal(xhrs[0].formData.get("file").name, "dropped.txt");
});

test("client size limit fails the file without creating an XHR", () => {
  const { root, xhrs, states } = setup({ maxFileSize: "5" });
  choose(root, [selectedFile("too-big.txt", { size: 10 })]);

  assert.equal(xhrs.length, 0);
  assert.deepEqual(states.at(-1).failed[0], {
    id: "upload-1",
    name: "too-big.txt",
    code: "blob_too_large",
    message: "Este arquivo passou do tamanho máximo permitido.",
    detail: "Arquivo excede o limite configurado no navegador.",
  });
});

test("failed items can be dismissed or cleared by server events", () => {
  const { root, xhrs, handlers, states } = setup();
  choose(root, [selectedFile("one.txt"), selectedFile("two.txt")]);
  xhrs[0].load(422, '{"code":"invalid_filename","message":"Nome inválido."}');
  xhrs[1].load(422, '{"code":"invalid_filename","message":"Nome inválido."}');

  handlers.get("upload_queue_dismiss_failed")({ id: "upload-1" });
  assert.deepEqual(states.at(-1).failed.map(({ id }) => id), ["upload-2"]);

  handlers.get("upload_queue_clear_failed")({});
  assert.deepEqual(states.at(-1).failed, []);
});

test("destroyed aborts active XHRs and removes listeners", () => {
  const { root, xhrs, hook, removedHandlers } = setup();
  choose(root, [selectedFile("running.txt")]);
  hook.destroyed();

  assert.equal(xhrs[0].abortCalls, 1);
  assert.equal(root.listeners.get("change").size, 0);
  assert.equal(root.dropzone.listeners.get("drop").size, 0);
  assert.deepEqual(removedHandlers.sort(), [
    "upload_manager_visibility",
    "upload_queue_cancel",
    "upload_queue_clear_failed",
    "upload_queue_dismiss_failed",
  ]);
});
