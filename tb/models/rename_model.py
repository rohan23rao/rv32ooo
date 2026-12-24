"""Reference for the free list and the map table: plain Python lists that
follow the rename rules one instruction at a time."""


class RenameModel:
    def __init__(self, nphys=64, ckpts=4):
        self.spec = list(range(32))
        self.committed = list(range(32))
        self.free = list(range(32, nphys))
        self.inflight = []                  # (rd, pd, old), oldest first
        self.ckpt = [None] * ckpts          # (map, free list, in-flight count)
        self.base = 0                       # instructions committed so far

    def rename(self, rd):
        pd = self.free.pop(0)
        old = self.spec[rd]
        self.spec[rd] = pd
        self.inflight.append((rd, pd, old))
        return pd, old

    def save(self, c):
        self.ckpt[c] = (list(self.spec), self.base + len(self.inflight))

    def _drop_to(self, n):
        """Undo rename down to n instructions in flight."""
        gone = [pd for _, pd, _ in self.inflight[n:]]
        self.inflight = self.inflight[:n]
        self.free = gone + self.free

    def restore(self, c):
        m, count = self.ckpt[c]
        self._drop_to(count - self.base)
        self.spec = list(m)

    def commit(self):
        rd, pd, old = self.inflight.pop(0)
        self.base += 1
        self.committed[rd] = pd
        self.free.append(old)
        return rd, pd, old

    def flush(self):
        self._drop_to(0)
        self.spec = list(self.committed)
