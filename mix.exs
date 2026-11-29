defmodule Effectorio.MixProject do
  use Mix.Project

  def project do
    [
      app: :effectorio,
      version: "0.1.0",
      elixir: "~> 1.18",
      # Upstream EYG packages publish Gleam source only; mix_gleam compiles them
      # to BEAM modules with the Gleam compiler.
      archives: [mix_gleam: "~> 0.6"],
      aliases: [
        "deps.get": [&serial_hex_fetch/1, "deps.get", "gleam.deps.get"]
      ],
      prune_code_paths: false,
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto]]

  defp deps do
    [
      {:eyg_parser, "0.5.2"},
      {:eyg_analysis, "3.0.1"},
      {:eyg_interpreter, "9.0.0"},
      {:phoenix, "~> 1.8.0"},
      {:phoenix_live_view, "~> 1.1.0"},
      {:bandit, "~> 1.8"}
    ]
  end

  # Parallel Hex fetches race with mix_gleam's dependency rewriting and can leave
  # a package half extracted, so fetch one package at a time.
  defp serial_hex_fetch(_args) do
    if System.get_env("HEX_HTTP_CONCURRENCY") in [nil, ""],
      do: System.put_env("HEX_HTTP_CONCURRENCY", "1")
  end
end
