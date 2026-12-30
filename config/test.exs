import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :argon2_elixir, t_cost: 1, m_cost: 8

config :inkfish, :env, :test

# Keep the encrypted secret store out of the developer's real
# ~/.config/inkfish/secrets during tests.
config :inkfish, :secrets_dir, "/tmp/ex_unit/inkfish-secrets"

# The memsup/cpu_sup port programs print "Erlang has closed" to stderr when the
# VM shuts down, which is noise in the test output. Nothing in the suite uses
# them; dev and prod keep both.
config :os_mon, start_memsup: false, start_cpu_sup: false

config :inkfish, :time_zone, "Africa/Nairobi"
config :local_time, :time_zone, "Africa/Nairobi"

config :inkfish, :git_clone_size, "100m"
config :inkfish, :git_submit_size, "5m"

config :inkfish, :git_max_files, 2000

config :inkfish,
       :git_ignore,
       ~w(node_modules .pnpm bower_components .venv venv __pycache__ .tox .eggs
          .pytest_cache .mypy_cache .cache target dist build .gradle .next .nuxt
          coverage)

config :inkfish, :git_allowed_protocols, "https:http:git:file"

# A real tmpfs mount takes milliseconds; keep the bound short so a broken
# mount fails fast instead of hanging the suite.
config :inkfish, :tempfs_timeout_ms, 2_000

# `Archive.safe_extract/3` bounds the whole extraction pipeline (mount, tar,
# Erlang VM boot, one `readlink -f` fork per relative symlink, copy-out) with
# its own, more generous default. Keep the test bound tight so a broken mount
# still fails fast rather than waiting out the production default.
config :inkfish, :extract_timeout_ms, 5_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :inkfish, InkfishWeb.Endpoint,
  http: [port: 4002],
  server: true

# Configure your database
config :inkfish, Inkfish.Repo,
  username: "inkfish",
  password: "oobeiGait3ie",
  database: "inkfish_test#{System.get_env("MIX_TEST_PARTITION")}",
  hostname: "localhost",
  pool: Ecto.Adapters.SQL.Sandbox

config :phoenix_test,
  endpoint: InkfishWeb.Endpoint,
  otp_app: :inkfish,
  base_url: "http://localhost:4002"

config :ex_unit,
  tmp_dir: "/tmp/ex_unit"

# Print only warnings and errors during test
config :logger, level: :warning
