export function createUploadQueue({ maxConcurrent = 3 } = {}) {
  if (!Number.isInteger(maxConcurrent) || maxConcurrent < 1) {
    throw new RangeError("maxConcurrent must be a positive integer");
  }

  return {
    maxConcurrent,
    nextId: 1,
    pending: [],
    active: [],
    failed: [],
  };
}

export function enqueueFiles(queue, entries) {
  const pending = [...queue.pending];
  let nextId = queue.nextId;

  for (const entry of entries) {
    const file = entry.file;
    const item = {
      id: `upload-${nextId}`,
      file,
      name: entry.name ?? file.name,
      size: entry.size ?? file.size,
      folderRkey: entry.folderRkey ?? "",
      relativePath: entry.relativePath ?? file.webkitRelativePath ?? "",
    };

    pending.push(item);
    nextId += 1;
  }

  return { ...queue, nextId, pending };
}

export function activatePending(queue) {
  const available = Math.max(0, queue.maxConcurrent - queue.active.length);
  const promoted = queue.pending.slice(0, available);
  const started = promoted.map((item) => ({
    ...item,
    loaded: 0,
    total: item.size,
    percent: 0,
  }));

  if (started.length === 0) return { queue, started };

  return {
    queue: {
      ...queue,
      pending: queue.pending.slice(started.length),
      active: [...queue.active, ...started],
    },
    started,
  };
}

export function updateProgress(queue, id, loaded, total) {
  const active = queue.active.map((item) => {
    if (item.id !== id) return item;

    const percent =
      total > 0 ? Math.min(100, Math.max(0, (loaded / total) * 100)) : 0;
    return { ...item, loaded, total, percent };
  });

  if (active.every((item, index) => item === queue.active[index])) return queue;
  return { ...queue, active };
}

export function settleActive(queue, id, outcome) {
  const item = queue.active.find((activeItem) => activeItem.id === id);
  if (!item) return queue;

  const active = queue.active.filter((activeItem) => activeItem.id !== id);
  if (outcome.status === "complete" || outcome.status === "cancelled") {
    return { ...queue, active };
  }

  if (outcome.status !== "failed") {
    throw new TypeError(`unsupported queue outcome: ${outcome.status}`);
  }

  const failed = [
    ...queue.failed,
    {
      id: item.id,
      name: item.name,
      size: item.size,
      code: outcome.code,
      message: outcome.message,
    },
  ].slice(-20);

  return { ...queue, active, failed };
}

export function cancelItem(queue, id) {
  if (queue.pending.some((item) => item.id === id)) {
    return {
      queue: {
        ...queue,
        pending: queue.pending.filter((item) => item.id !== id),
      },
      abortedActiveId: null,
    };
  }

  if (queue.active.some((item) => item.id === id)) {
    return {
      queue: {
        ...queue,
        active: queue.active.filter((item) => item.id !== id),
      },
      abortedActiveId: id,
    };
  }

  return { queue, abortedActiveId: null };
}

export function dismissFailed(queue, id) {
  return {
    ...queue,
    failed: queue.failed.filter((item) => item.id !== id),
  };
}

export function clearFailed(queue) {
  return { ...queue, failed: [] };
}

export function queueSnapshot(queue) {
  const active = queue.active.map(({ id, name, size, loaded, total, percent }) => ({
    id,
    name,
    size,
    loaded,
    total,
    percent,
  }));
  const pending = queue.pending.map(({ id, name, size }) => ({ id, name, size }));
  const failed = queue.failed.map(({ id, name, code, message }) => ({
    id,
    name,
    code,
    message,
  }));

  return {
    active,
    pending,
    failed,
    quota_error: failed.some(({ code }) => code === "storage_quota_exceeded"),
  };
}
