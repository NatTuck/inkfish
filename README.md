# Inkfish

## System Requirements

Minimum system requirements:

- A dedicated (virtual) server running Debian Stable
- 4 GB of RAM
- 50 GB of disk space

Recommended system requirements:

- A dedicated (virtual) server running Debian Stable
- 8+ GB of RAM
- 200 GB of disk space
- 4 dedicated CPU cores

## Deps

Partial system package dependencies:

```
sudo apt install docker.io docker-buildx graphicsmagick libipc-system-simple-perl
```

System user must be added to docker group.

Erlang, Elixir, and NodeJS need to be installed somehow. System
packages from Debian repos are likely to provide the best automatic
update behavior.

### erlexec on older glibc

The `erlexec` hex dependency ships a prebuilt `priv/exec-port` binary. On
distros with a glibc older than 2.42 (Debian stable, for example) that binary
fails at app start:

```
exec-port: /lib/x86_64-linux-gnu/libc.so.6: version `GLIBC_2.42' not found
```

which crashes the app with `{:port_exited_with_status, 1}` from
`:exec_app.start/2`. The prebuilt binary was built against a newer glibc than
the one on the machine.

Rebuild the port from source in the dep:

```
cd deps/erlexec/c_src && make
```

That writes `deps/erlexec/priv/exec-port`, and `_build/*/lib/erlexec/priv` is
a symlink to it, so no other step is needed. CI runs on ubuntu-latest and is
unaffected.

## Setting up dev environment

Install mise: <https://mise.jdx.dev/getting-started.html>

The toolchain is pinned in `.tool-versions`, which mise reads natively --
erlang, elixir, nodejs and pnpm. Run `mise install` in the repo to install
exactly those versions; there is no need to write a version number down
anywhere else.

Remember to install build deps for erlang, as listed for the erlang plugin
mise uses.

Keep `~/.local/share/mise/shims` ahead of any
`~/.local/share/mise/installs/*/bin` entries on `PATH`. The shims are what
resolve a tool through `.tool-versions`, while `mise activate` puts the install
directories first -- so a second toolchain installed beside the pinned one
would otherwise win. `scripts/start.sh` and the other scripts here fix this up
for themselves; see `scripts/install-mise.sh`.

Install tmptmptfs:

- Install rustup
- In support/tmptmtpfs do cargo build
- Then run sudo ./install.sh

Install dev deps:

```
sudo apt install inotify-tools
```

Install postgresql:

```
sudo apt install postgresql-all postgresql-client libpq-dev
```

Create dev user:

```
user$ sudo su - postgres
postgres$ createuser -d -P inkfish
password: oobeiGait3ie
```
