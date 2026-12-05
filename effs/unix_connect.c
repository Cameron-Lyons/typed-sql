// Unix domain socket connect with deadline for PostgreSQL local connections.
// Companion JS implementation: effs/unix_connect.js

#ifdef CID(unix_connect)
#ifndef TSQL_UNIX_CONNECT
#define TSQL_UNIX_CONNECT

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static u64 tsql_unix_deadline(u64 ms) {
  return ms != 0 ? io_tick() + ms * 1000000ull : 0;
}

static bool tsql_unix_late(u64 at) {
  return at != 0 && io_tick() >= at;
}

static Term tsql_unix_end(Env e, IoWork* w, int err) {
  int fd = (int)w->hand;
  if (err != 0 && fd >= 0) {
    close(fd);
  }
  free(w->data);
  return err != 0 ? io_fail(e, (u32)err, NULL) : io_done(e, io_hand(fd));
}

static Term tsql_unix_more(Env e, IoWork* w) {
  int fd = (int)w->hand;
  int err = 0;
  socklen_t len = sizeof(err);
  if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) != 0) {
    err = errno;
  }
  if (err == 0) {
    err = connect(fd, (struct sockaddr*)w->data, (socklen_t)w->made) == 0 ? 0 : errno;
  }
  if (err == 0 || err == EISCONN) {
    return tsql_unix_end(e, w, 0);
  }
  if (err == EINPROGRESS || err == EALREADY || err == EAGAIN || err == EINTR) {
    if (!tsql_unix_late(w->size)) {
      return io_wait_on(w, fd, POLLOUT, w->size, tsql_unix_more);
    }
    err = ETIMEDOUT;
  }
  return tsql_unix_end(e, w, err);
}

Term tsql_unix_connect_run(Env e, Term* f, IoWork* w) {
  u64 pn = 0;
  char* path = io_cstr(e, f[0], &pn);
  w->data = NULL;
  w->hand = -1;
  struct sockaddr_un at;
  if (path == NULL || pn == 0 || io_nul(path, pn) || pn >= sizeof(at.sun_path)) {
    free(path);
    return tsql_unix_end(e, w, EINVAL);
  }
  memset(&at, 0, sizeof(at));
  at.sun_family = AF_UNIX;
  memcpy(at.sun_path, path, pn);
  at.sun_path[pn] = '\0';
  free(path);
  w->data = io_mem(malloc(sizeof(at)));
  memcpy(w->data, &at, sizeof(at));
  w->made = (intptr_t)sizeof(at);
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) {
    return tsql_unix_end(e, w, errno);
  }
  w->hand = fd;
  int flags = fcntl(fd, F_GETFL);
  if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
    return tsql_unix_end(e, w, errno);
  }
  w->size = tsql_unix_deadline((u64)f[1]);
  return tsql_unix_more(e, w);
}

static void __attribute__((constructor)) tsql_unix_connect_use(void) {
  io_eff(CID(unix_connect), tsql_unix_connect_run);
}

#endif
#endif
