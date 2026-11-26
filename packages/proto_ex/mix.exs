defmodule KitsulanProto.MixProject do
  use Mix.Project

  # Сгенерированные модули контракта KitsuLAN (proto/kitsulan/*/v1).
  # lib/ целиком пишет tools/proto/generate.sh — руками не править.
  def project do
    [
      app: :kitsulan_proto,
      version: "0.0.0",
      elixir: "~> 1.20",
      elixirc_options: [warnings_as_errors: true],
      deps: deps()
    ]
  end

  def application, do: []

  # Версия рантайма совпадает с версией генератора protoc-gen-elixir.
  defp deps, do: [{:protobuf, "~> 0.17.1"}]
end
