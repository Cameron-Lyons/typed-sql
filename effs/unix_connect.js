// Unix domain socket connect with deadline for PostgreSQL local connections.
// Companion C implementation: effs/unix_connect.c

function tsql_unix_deadline(ms) {
  const n = Number(ms);
  return n !== 0 ? performance.now() + n : 0;
}

function tsql_unix_late(at) {
  return at !== 0 && performance.now() >= at;
}

function tsql_unix_timedout() {
  return io_sys().mac ? 60 : 110;
}

function unix_connect(path, ms, k) {
  const sys = io_sys();
  const bytes = new TextEncoder().encode(path);
  const maxPath = sys.mac ? 104 : 108;
  if (bytes.length === 0 || bytes.length >= maxPath || bytes.includes(0)) {
    return io_fail(22);
  }
  const addr = new Uint8Array(sys.mac ? 106 : 110);
  if (sys.mac) {
    addr[0] = addr.length;
    addr[1] = 1; // AF_UNIX
  } else {
    addr[0] = 1; // AF_UNIX
    addr[1] = 0;
  }
  addr.set(bytes, 2);
  const fd = sys.socket(1, 1, 0); // AF_UNIX, SOCK_STREAM
  if (fd < 0) {
    return io_fail(sys.errno());
  }
  const at = tsql_unix_deadline(ms);
  const end = (code) => {
    if (code !== 0) {
      sys.close(fd);
      return io_fail(code);
    }
    return io_done(fd);
  };
  const error = () => {
    const v = new Int32Array([0]);
    const l = new Uint32Array([4]);
    return sys.getsockopt(fd, sys.mac ? 0xffff : 1, sys.mac ? 0x1007 : 4,
      sys.ptr(v), sys.ptr(l)) < 0 ? sys.errno() : v[0];
  };
  const flags = sys.fcntl(fd, 3, 0);
  if (flags < 0 || sys.fcntl(fd, 4, flags | (sys.mac ? 4 : 0x800)) < 0) {
    return end(sys.errno());
  }
  const pending = sys.mac ? [36, 37, 35, 4] : [115, 114, 11, 4];
  const done = sys.mac ? 56 : 106;
  const go = () => {
    const failed = error();
    if (failed !== 0) {
      return end(failed);
    }
    const code = sys.connect(fd, sys.ptr(addr), addr.length) >= 0 ? 0 : sys.errno();
    if (code === 0 || code === done) {
      return end(0);
    }
    if (pending.includes(code)) {
      if (tsql_unix_late(at)) {
        return end(tsql_unix_timedout());
      }
      io_park_on(fd, true, k, go, at);
      return undefined;
    }
    return end(code);
  };
  return go();
}

io_eff(CID(unix_connect), unix_connect);
