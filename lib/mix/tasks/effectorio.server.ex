defmodule Mix.Tasks.Effectorio.Server do
  use Mix.Task
  alias Effectorio.{Server, ServerConsole, Web}

  @shortdoc "Run Factorio and the dashboard (q quits; r restarts Factorio)"

  @impl true
  def run(args) do
    web_opts =
      case OptionParser.parse(args, strict: [web_port: :integer]) do
        {[], [], []} -> []
        {[web_port: port], [], []} when port in 1..65_535 -> [port: port]
        _ -> Mix.raise("Usage: mix effectorio.server [--web-port PORT]")
      end

    Mix.Task.run("app.start")

    case Web.start_link(web_opts) do
      {:ok, dashboard} ->
        try do
          Mix.shell().info("Factory controller dashboard at #{Web.Endpoint.url()}")
          run_server()
        after
          Supervisor.stop(dashboard)
        end

      {:error, reason} ->
        Mix.raise("Could not start the factory dashboard (#{inspect(reason)})")
    end
  end

  defp run_server do
    server =
      case Server.start_link() do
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
