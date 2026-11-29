defmodule Effectorio.Eyg.AdapterStdio do
  @moduledoc false

  def reply(args), do: [JSON.encode!(result(args)), "\n"]

  defp result([]) do
    input = IO.binread(:stdio, 64_001)

    with true <- is_binary(input) and byte_size(input) <= 64_000,
         {:ok, request} <- JSON.decode(input),
         {port, ""} <- Integer.parse(System.get_env("FACTORIO_RCON_PORT", "27015")) do
      case Application.ensure_all_started(:effectorio) do
        {:ok, _} ->
          Effectorio.Eyg.Adapter.execute(request, config(port))

        {:error, _} ->
          rejected("Adapter build could not start; run mix compile before launching Pi")
      end
    else
      _ -> rejected("Invalid JSON request or operator port; stdin limit is 64000 bytes")
    end
  rescue
    _ -> rejected("Adapter failed; inspect artifacts and world before retrying", true)
  end

  defp result(_), do: rejected("Adapter accepts no command-line arguments")

  defp config(port) do
    bot = Effectorio.Bot.operator_default()

    %{
      host: System.get_env("FACTORIO_RCON_HOST", "localhost"),
      port: port,
      password: System.get_env("FACTORIO_RCON_PASSWORD", ""),
      bot: bot,
      memory_root: memory_root(System.get_env("FACTORIO_EYG_MEMORY_ROOT"), bot),
      allow_respawn: System.get_env("FACTORIO_EYG_ALLOW_RESPAWN") == "true",
      artifact_root: System.get_env("FACTORIO_EYG_ARTIFACT_ROOT", "tmp/factorio-eyg")
    }
  end

  defp memory_root(root, bot) when bot != "default" and is_binary(root) and root != "",
    do: Path.join([root, "bots", bot])

  defp memory_root(root, _bot), do: root

  defp rejected(error, recovery_required \\ false),
    do: %{
      success: false,
      error: error,
      value: nil,
      artifact_dir: nil,
      recovery_required: recovery_required
    }
end
