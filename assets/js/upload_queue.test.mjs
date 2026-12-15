import assert from "node:assert/strict";
import test from "node:test";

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

function file(name, size = 10, relativePath = "") {
  return { name, size, webkitRelativePath: relativePath };
}

function enqueue(queue, names) {
  return enqueueFiles(
    queue,
    names.map(([name, size, relativePath]) => ({
      file: file(name, size, relativePath),
      name,
      size,
      folderRkey: "",
      relativePath,
    })),
  );
}

test("queue defaults to three concurrent uploads and starts ids at one", () => {
  const queue = createUploadQueue();
  assert.deepEqual(queue, {
    maxConcurrent: 3,
    nextId: 1,
    pending: [],
    active: [],
    failed: [],
  });

  const queued = enqueue(queue, [["one.txt", 10], ["two.txt", 20]]);
  assert.deepEqual(queued.pending.map(({ id }) => id), ["upload-1", "upload-2"]);
  assert.equal(queued.nextId, 3);
});

test("queue validates a positive integer concurrency limit", () => {
  assert.throws(() => createUploadQueue({ maxConcurrent: 0 }), RangeError);
  assert.throws(() => createUploadQueue({ maxConcurrent: 1.5 }), RangeError);
});

test("enqueue preserves file metadata and assigns sequential ids", () => {
  const selected = file("photo.jpg", 42, "trip/day/photo.jpg");
  const queue = enqueueFiles(createUploadQueue(), [
    {
      file: selected,
      name: "photo.jpg",
      size: 42,
      folderRkey: "folder-1",
      relativePath: "trip/day/photo.jpg",
    },
    {
      file: file("notes.txt", 8),
      name: "notes.txt",
      size: 8,
      folderRkey: "",
      relativePath: "",
    },
  ]);

  assert.equal(queue.pending[0].file, selected);
  assert.deepEqual(
    queue.pending.map(({ id, name, size, folderRkey, relativePath }) => ({
      id,
      name,
      size,
      folderRkey,
      relativePath,
    })),
    [
      {
        id: "upload-1",
        name: "photo.jpg",
        size: 42,
        folderRkey: "folder-1",
        relativePath: "trip/day/photo.jpg",
      },
      {
        id: "upload-2",
        name: "notes.txt",
        size: 8,
        folderRkey: "",
        relativePath: "",
      },
    ],
  );
});

test("activation promotes pending items only up to the concurrency limit", () => {
  let queue = enqueue(createUploadQueue({ maxConcurrent: 2 }), [
    ["one.txt", 10],
    ["two.txt", 20],
    ["three.txt", 30],
  ]);

  const first = activatePending(queue);
  queue = first.queue;
  assert.deepEqual(first.started.map(({ id }) => id), ["upload-1", "upload-2"]);
  assert.deepEqual(
    queue.active.map(({ loaded, total, percent }) => ({ loaded, total, percent })),
    [
      { loaded: 0, total: 10, percent: 0 },
      { loaded: 0, total: 20, percent: 0 },
    ],
  );
  assert.deepEqual(queue.pending.map(({ id }) => id), ["upload-3"]);

  const noSlot = activatePending(queue);
  assert.strictEqual(noSlot.queue, queue);
  assert.deepEqual(noSlot.started, []);
});

test("progress updates values and clamps percent to the range 0 through 100", () => {
  let queue = enqueue(createUploadQueue({ maxConcurrent: 1 }), [["one.txt", 100]]);
  queue = activatePending(queue).queue;
  queue = updateProgress(queue, "upload-1", 35, 70);
  assert.deepEqual(
    (({ loaded, total, percent }) => ({ loaded, total, percent }))(queue.active[0]),
    { loaded: 35, total: 70, percent: 50 },
  );

  queue = updateProgress(queue, "upload-1", 150, 100);
  assert.equal(queue.active[0].percent, 100);
  queue = updateProgress(queue, "upload-1", -5, 100);
  assert.equal(queue.active[0].percent, 0);
  assert.strictEqual(updateProgress(queue, "missing", 1, 2), queue);
});

test("pending and active cancellation return the required transition", () => {
  let queue = enqueue(createUploadQueue({ maxConcurrent: 1 }), [
    ["one.txt", 10],
    ["two.txt", 20],
  ]);
  queue = activatePending(queue).queue;

  const pending = cancelItem(queue, "upload-2");
  assert.equal(pending.abortedActiveId, null);
  assert.deepEqual(pending.queue.pending, []);

  const active = cancelItem(pending.queue, "upload-1");
  assert.equal(active.abortedActiveId, "upload-1");
  assert.deepEqual(active.queue.active, []);
  assert.deepEqual(cancelItem(active.queue, "unknown"), {
    queue: active.queue,
    abortedActiveId: null,
  });
});

test("complete and cancelled outcomes remove active entries", () => {
  for (const status of ["complete", "cancelled"]) {
    let queue = enqueue(createUploadQueue({ maxConcurrent: 1 }), [["one.txt", 10]]);
    queue = activatePending(queue).queue;
    queue = settleActive(queue, "upload-1", { status });
    assert.deepEqual(queue.active, []);
    assert.deepEqual(queue.failed, []);
  }
});

test("failed outcomes move metadata into the recent failures list", () => {
  let queue = enqueue(createUploadQueue({ maxConcurrent: 1 }), [["bad.txt", 10]]);
  queue = activatePending(queue).queue;
  queue = settleActive(queue, "upload-1", {
    status: "failed",
    code: "storage_quota_exceeded",
    message: "O espaço da comunidade acabou.",
  });

  assert.deepEqual(queue.active, []);
  assert.deepEqual(queue.failed, [
    {
      id: "upload-1",
      name: "bad.txt",
      size: 10,
      code: "storage_quota_exceeded",
      message: "O espaço da comunidade acabou.",
    },
  ]);
});

test("failed items are capped at the 20 most recent", () => {
  let queue = createUploadQueue({ maxConcurrent: 1 });
  for (let index = 0; index < 21; index += 1) {
    queue = enqueue(queue, [[`file-${index}.txt`, 1]]);
    const id = `upload-${index + 1}`;
    queue = activatePending(queue).queue;
    queue = settleActive(queue, id, {
      status: "failed",
      code: "upload_failed",
      message: "Falha.",
    });
  }

  assert.equal(queue.failed.length, 20);
  assert.equal(queue.failed[0].id, "upload-2");
  assert.equal(queue.failed[19].id, "upload-21");
});

test("dismiss and clear remove failed items", () => {
  let queue = createUploadQueue({ maxConcurrent: 1 });
  queue = enqueue(queue, [["one.txt", 1], ["two.txt", 1]]);
  queue = activatePending(queue);
  queue = settleActive(queue.queue, "upload-1", {
    status: "failed",
    code: "upload_failed",
    message: "Falha 1.",
  });
  queue = activatePending(queue).queue;
  queue = settleActive(queue, "upload-2", {
    status: "failed",
    code: "storage_quota_exceeded",
    message: "Falha 2.",
  });

  assert.deepEqual(queueSnapshot(queue).failed.map(({ id }) => id), [
    "upload-1",
    "upload-2",
  ]);
  assert.equal(queueSnapshot(queue).quota_error, true);

  queue = dismissFailed(queue, "upload-2");
  assert.deepEqual(queue.failed.map(({ id }) => id), ["upload-1"]);
  assert.equal(queueSnapshot(queue).quota_error, false);
  queue = clearFailed(queue);
  assert.deepEqual(queue.failed, []);
});

test("snapshot matches the wire shape and excludes File objects", () => {
  let queue = enqueue(createUploadQueue({ maxConcurrent: 1 }), [
    ["active.txt", 10],
    ["waiting.txt", 20],
  ]);
  queue = activatePending(queue).queue;
  queue = updateProgress(queue, "upload-1", 5, 10);

  assert.deepEqual(queueSnapshot(queue), {
    active: [
      {
        id: "upload-1",
        name: "active.txt",
        size: 10,
        loaded: 5,
        total: 10,
        percent: 50,
      },
    ],
    pending: [{ id: "upload-2", name: "waiting.txt", size: 20 }],
    failed: [],
    quota_error: false,
  });
  assert.doesNotThrow(() => JSON.stringify(queueSnapshot(queue)));
  assert.equal(Object.hasOwn(queueSnapshot(queue).active[0], "file"), false);
});

test("failed entries keep optional transport diagnostics", () => {
  let queue = enqueue(createUploadQueue({ maxConcurrent: 1 }), [["busy.txt", 10]]);
  queue = activatePending(queue).queue;
  queue = settleActive(queue, "upload-1", {
    status: "failed",
    code: "database_busy",
    message: "O servidor estava ocupado.",
    http_status: 503,
    detail: "Banco ocupado ou indisponivel durante o registro (database_error).",
    request_id: "req-1",
  });

  const expected = {
    id: "upload-1",
    name: "busy.txt",
    code: "database_busy",
    message: "O servidor estava ocupado.",
    http_status: 503,
    detail: "Banco ocupado ou indisponivel durante o registro (database_error).",
    request_id: "req-1",
  };

  assert.deepEqual(queue.failed[0], { size: 10, ...expected });
  assert.deepEqual(queueSnapshot(queue).failed, [expected]);
});

test("failed entries omit invalid optional diagnostics", () => {
  let queue = enqueue(createUploadQueue({ maxConcurrent: 1 }), [["bad.txt", 10]]);
  queue = activatePending(queue).queue;
  queue = settleActive(queue, "upload-1", {
    status: "failed",
    code: "upload_failed",
    message: "Falha.",
    http_status: 99,
    detail: "",
    request_id: 42,
  });

  assert.deepEqual(queue.failed[0], {
    id: "upload-1",
    name: "bad.txt",
    size: 10,
    code: "upload_failed",
    message: "Falha.",
  });
  assert.deepEqual(queueSnapshot(queue).failed[0], {
    id: "upload-1",
    name: "bad.txt",
    code: "upload_failed",
    message: "Falha.",
  });
});
