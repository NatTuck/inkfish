defmodule Inkfish.MixProject do
  use Mix.Project

  def project do
    [
      app: :inkfish,
      version: "0.1.0",
      elixir: "~> 1.14",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps()
    ]
  end

  def cli do
    [
      preferred_envs: [test_all: :test]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Inkfish.Application, []},
      extra_applications: [:logger, :runtime_tools, :os_mon]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:argon2_elixir, "~> 4.0"},
      {:phoenix, "~> 1.8"},
      {:phoenix_ecto, "~> 4.4"},
      {:ecto, "~> 3.14"},
      {:ecto_sql, "~> 3.14"},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_html, "~> 4.4"},
      {:phoenix_html_helpers, "~> 1.0"},
      {:phoenix_view, "~> 2.0"},
      {:phoenix_live_view, "~> 1.2"},
      {:phoenix_live_dashboard, "~> 0.9"},
      {:telemetry_metrics, "~> 1.1"},
      {:telemetry_poller, "~> 1.0"},
      {:ecto_psql_extras, "~> 0.6"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:bandit, "~> 1.0"},
      {:decimal, "~> 3.1"},
      {:erlexec, "~> 2.2"},
      {:gmex, "~> 0.1"},
      {:tzdata, "~> 1.0"},
      {:mdex, "~> 0.14"},
      {:mdex_gfm, "~> 0.1"},
      {:mdex_native, "~> 0.5"},
      {:html_sanitize_ex, "~> 1.4"},
      {:inflex, "~> 2.0"},
      {:singleton, "~> 1.3"},
      {:swoosh, "~> 1.11"},
      {:gen_smtp, "~> 1.2"},
      {:req, "~> 0.7"},
      {:ok, "~> 2.3"},
      {:briefly, "~> 0.5.0"},
      {:igniter, "~> 0.1"},
      {:csv, "~> 3.2"},
      {:local_time, "~> 0.2.0"},
      {:methods, "~> 0.1.0"},
      {:heroicons, "~> 0.5.5"},
      {:cpu_info, "~> 0.2.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_copy, "~> 0.1.3", runtime: Mix.env() == :dev},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      # TODO: back to the hex release once a version after 0.8.0 ships. Since
      # 2026-12-28 github.com serves a longer certificate chain, which the
      # `depth: 2` in 0.8.0's downloader rejects with
      # {:bad_cert, :max_path_length_reached}, breaking `mix sass` and the
      # CI "Compile assets" step. This is the fix for CargoSense/dart_sass#70;
      # the `depth: 1` is what makes Mix fetch that PR commit by sha.
      {:dart_sass,
       github: "CargoSense/dart_sass",
       ref: "c76bbe0d0cd96f15ef0890db0d78697bed16c3fa",
       depth: 1,
       runtime: Mix.env() == :dev},
      {:ex_machina, "~> 2.7", only: :test},
      {:phoenix_test_playwright, "~> 0.19", only: :test},
      {:floki, ">= 0.30.0", only: :test},
      {:mimic, "~> 2.5", only: :test}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      deps: [
        "deps.get",
        "cmd pnpm install --dir assets",
        "esbuild.install",
        "sass.install"
      ],
      setup: ["deps.get", "ecto.setup", "assets.install"],
      "assets.install": ["cmd pnpm install --dir assets", "phx.copy katex"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: [
        "ecto.create --quiet",
        "ecto.migrate --quiet",
        "phx.copy katex",
        "test"
      ],
      "setup.test": [
        "deps.get",
        "cmd pnpm install --dir assets",
        "cmd pnpm --dir assets exec playwright install chromium",
        "phx.copy katex",
        "ecto.create --quiet",
        "ecto.migrate --quiet"
      ],
      test_all: [
        "esbuild default",
        "sass default",
        "test",
        "cmd pnpm --dir assets test"
      ],
      precommit: ["format --check-formatted", "compile --warnings-as-errors"],
      "assets.deploy": [
        "phx.copy default",
        "phx.copy bs_icons",
        "phx.copy katex",
        "esbuild default --minify",
        "sass default --no-source-map --style=compressed",
        "phx.digest"
      ]
    ]
  end
end
