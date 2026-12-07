defmodule Mix.Tasks.Effectorio.Server do
  use Mix.Task
  alias Effectorio.{Server, ServerConsole, Web}

  @shortdoc "Run Factorio and the dashboard (q quits; r restarts Factorio)"
  @moduledoc """
  Runs Factorio and the factory dashboard.

      mix effectorio.server [--save NAME] [--web-port PORT] [--web-host HOST]

  `--save NAME` starts `factorio/saves/NAME.zip` (default `my-save`). Restarts
  reload the same save. `--web-host HOST` (repeatable) also accepts the
  dashboard under that host name, for example behind `tailscale serve`.
  """
  @saves "factorio/saves"
  @usage "Usage: mix effectorio.server [--save NAME] [--web-port PORT] [--web-host HOST]"

  @impl true
  def run(args) do
    {web_opts, save} =
      case OptionParser.parse(args, strict: [web_port: :integer, web_host: :keep, save: :string]) do
        {opts, [], []} -> {web_opts(opts), save(opts)}
        _ -> Mix.raise(@usage)
      end

    Mix.Task.run("app.start")

    case Web.start_link(web_opts) do
      {:ok, dashboard} ->
        try do
          Mix.shell().info("Factory controller dashboard at #{Web.Endpoint.url()}")
          Mix.shell().info("Starting save #{save}")
          run_server(save)
        after
          Supervisor.stop(dashboard)
        end

      {:error, reason} ->
        Mix.raise("Could not start the factory dashboard (#{inspect(reason)})")
    end
  end

  defp web_opts(opts) do
    port =
      case Keyword.fetch(opts, :web_port) do
        {:ok, port} when port in 1..65_535 -> [port: port]
        {:ok, _} -> Mix.raise(@usage)
        :error -> []
      end

    hosts =
      for host <- Keyword.get_values(opts, :web_host) do
        host = host |> String.downcase() |> String.trim_trailing(".")

        if host =~ ~r/\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*\z/,
          do: host,
          else: Mix.raise("Invalid --web-host #{inspect(host)}. #{@usage}")
      end

    port ++ if(hosts == [], do: [], else: [hosts: hosts])
  end

  defp save(opts) do
    save = Keyword.get(opts, :save, "my-save") |> String.replace_suffix(".zip", "")

    cond do
      not (save =~ ~r/\A[A-Za-z0-9_-][A-Za-z0-9._-]*\z/) ->
        Mix.raise("Invalid save name #{inspect(save)}. #{@usage}")

      not File.regular?(Path.join(@saves, save <> ".zip")) ->
        Mix.raise("No save #{@saves}/#{save}.zip. Available: #{Enum.join(saves(), ", ")}")

      true ->
        save
    end
  end

  defp saves do
    Path.wildcard(Path.join(@saves, "*.zip"))
    |> Enum.map(&Path.basename(&1, ".zip"))
    |> Enum.reject(&String.starts_with?(&1, "_autosave"))
  end

  defp run_server(save) do
    server =
      case Server.start_link(args: [save]) do
        {:ok, server} -> server
        {:error, reason} -> Mix.raise("Could not start Factorio (#{inspect(reason)})")
      end

    # SIGTERM performs the same orderly shutdown as Server.stop/1 from IEx.
    System.trap_signal(:sigterm, fn -> safe_stop(server) end)
    System.at_exit(fn _ -> safe_stop(server) end)

    case ServerConsole.run(server) do
      :ok ->
        :ok

      {:error, {:exit_status, code}} ->
        Mix.raise("Factorio exited with status #{code}")

      {:error, reason} ->
        Mix.raise(
          "Server lifecycle failed: #{inspect(reason)}; inspect the native process before restarting"
        )
    end
  end

  defp safe_stop(server) do
    if Process.alive?(server), do: Server.stop(server)
  catch
    :exit, _ -> :ok
  end
end
