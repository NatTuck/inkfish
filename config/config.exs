# This file is responsible for configuring your application
# and its dependencies with the aid of the Mix.Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :inkfish, Inkfish.Users.User,
  domain: "example.com",
  domains: ["usnh.edu", "example.com", "example.org"]

config :inkfish,
  ecto_repos: [Inkfish.Repo],
  generators: [timestamp_type: :utc_datetime]

config :inkfish, Inkfish.Repo, migration_timestamps: [type: :utc_datetime]

config :inkfish, Inkfish.AgJobs, resources: [cores: 4, megs: 8192]

# Directory for the encrypted secret store (see Inkfish.Secrets). Defaults to
# ~/.config/inkfish/secrets, next to the other deployment secrets.
config :inkfish, :secrets_dir, "~/.config/inkfish/secrets"

# Configures the endpoint
config :inkfish, InkfishWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  url: [host: "localhost"],
  secret_key_base:
    "V2mJIKEOJpyjppjtVUT2Zl4Rc24vEyI9FPA0DUQE/UW9ZmPLr/uRsgofj5E3yJnp",
  render_errors: [
    formats: [html: InkfishWeb.ErrorHTML, json: InkfishWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Inkfish.PubSub,
  live_view: [signing_salt: "37rUe00e"]

config :inkfish, Inkfish.Mailer, adapter: Swoosh.Adapters.Local
config :swoosh, :api_client, Swoosh.ApiClient.Req

# Configures Elixir's Logger
config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Never write the secret store's values to the request log. Phoenix's default
# list is ["password", "token"]; the admin secrets form posts `secret[value]`,
# whose key does not match either.
config :phoenix, :filter_parameters, ["password", "token", "secret", "value"]

# Force a default time zone.
config :elixir, :time_zone_database, Tzdata.TimeZoneDatabase
config :inkfish, :time_zone, "America/New_York"
config :local_time, :time_zone, "America/New_York"

# Use more recent docker API.
config :inkfish, :docker, version: "v1.44"

config :esbuild,
  version: "0.28.2",
  default: [
    # `--jsx=automatic` matches what Babel (jest) and eslint already assume:
    # JSX compiles to `react/jsx-runtime`, so a module does not need a `React`
    # binding. Without it esbuild emits `React.createElement` and a missing
    # import fails in the browser only -- every gate stays green.
    args:
      ~w(js/app.js --bundle --target=es2018 --jsx=automatic --outdir=../priv/static/assets),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

# Bootstrap 5 and Bootswatch are `@import`-based, so `css/app.scss` cannot move
# to `@use` yet -- `--quiet-deps` drops the deprecation warnings that come from
# those files, and `--silence-deprecation=import` drops the four that point at
# our own `@import` lines. Both are the same warning we cannot act on until
# Bootstrap 6, and everything else stays visible.
config :dart_sass,
  version: "1.108.1",
  default: [
    args: ~w(--load-path=./node_modules --quiet-deps
             --silence-deprecation=import
             css/app.scss ../priv/static/assets/app.css),
    cd: Path.expand("../assets", __DIR__)
  ]

config :phoenix_copy,
  default: [
    source: Path.expand("../assets/static/", __DIR__),
    destination: Path.expand("../priv/static/", __DIR__),
    debounce: 100
  ],
  bs_icons: [
    source:
      Path.expand("../assets/node_modules/bootstrap-icons/icons/", __DIR__),
    destination: Path.expand("../priv/static/images/icons/", __DIR__),
    debounce: 100
  ],
  katex: [
    source: Path.expand("../assets/node_modules/katex/dist/", __DIR__),
    destination: Path.expand("../priv/static/assets/katex/", __DIR__),
    debounce: 100
  ]

# Default to local llama.cpp
config :inkfish, :openai,
  api_key: "",
  organization_key: "",
  # Optional settings
  base_url: "http://localhost:8080/v1",
  http_options: [recv_timeout: 900_000]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{Mix.env()}.exs"
