defmodule Kitsulan.MixProject do
  use Mix.Project

  def project do
    [
      app: :kitsulan,
      version: "0.8.0-alpha.1",
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      listeners: [Phoenix.CodeReloader]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Kitsulan.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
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
      {:phoenix, "~> 1.8.17"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      # Метрики для Prometheus (Р339): `KitsulanWeb.Telemetry`, внутренний порт `KitsulanWeb.Metrics`.
      {:peep, "~> 6.0"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"},
      {:argon2_elixir, "~> 4.1"},
      # Passkey (WebAuthn, Р29, Ш5.5): регистрация и вход ключом.
      {:wax_, "0.7.0"},
      {:gen_smtp, "~> 1.3.0"},
      {:jose, "~> 1.11"},
      {:req, "~> 0.5"},
      # Кеш в памяти (Р311): сессии, маршруты каналов, настройки — `Kitsulan.Cache` поверх Nebulex.
      {:nebulex, "~> 3.1"},
      {:nebulex_local, "~> 3.1"},
      # Панель администратора (Р298): страницы на сервере по образцу fluxer_admin, живые по событиям.
      {:phoenix_live_view, "~> 1.2"},
      {:phoenix_html, "~> 4.4"},
      # Стили панели — Tailwind отдельной программой, без Node (mix tailwind.install).
      {:tailwind, "~> 0.5.2", runtime: Mix.env() == :dev},
      # Разбор HTML в тестах LiveView.
      {:lazy_html, "~> 0.1.16", only: :test},
      # WebSocket-клиент для тестов шлюза.
      {:mint_web_socket, "~> 1.0", only: :test},
      # NIF на Rust: журнал зашифрованных звонков (Ш7д, Р325; native/kitsulan_e2e_nif) поверх
      # того же крейта, что у клиентов (clients/e2e), и ML-DSA-44 ключа инстанса (Р366;
      # native/kitsulan_instance_nif).
      {:rustler, "0.38.0", runtime: false},
      # Сгенерированный контракт (proto/kitsulan/*/v1), tools/proto/generate.sh.
      {:kitsulan_proto, path: "../../packages/proto_ex"}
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
      setup: ["deps.get", "ecto.setup"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      # Рабочая роль (Р314) — до миграций: они выдают ей права.
      test: ["ecto.create --quiet", "kitsulan.app_role", "ecto.migrate --quiet", "test"],
      # Стили панели администратора (Р298): в релиз — сжатые.
      "assets.setup": ["tailwind.install --if-missing"],
      "assets.build": ["tailwind admin"],
      "assets.deploy": ["tailwind admin --minify"],
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "test"]
    ]
  end
end
