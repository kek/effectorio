defmodule Mix.Tasks.Effectorio.Web do
  use Mix.Task
  @shortdoc "Run the local LiveView dashboard for the Pi factory controller"

  @impl true
  def run(args) do
    port =
      case OptionParser.parse(args, strict: [port: :integer]) do
        {[], [], []} -> 4000
        {[port: port], [], []} when port in 1..65_535 -> port
        _ -> Mix.raise("Usage: mix effectorio.web [--port PORT]")
      end

    Mix.Task.run("app.start")

    case Effectorio.Web.start_link(port: port) do
      {:ok, _supervisor} ->
        Mix.shell().info("Factory controller dashboard at http://127.0.0.1:#{port}")
        Process.sleep(:infinity)

      {:error, reason} ->
        Mix.raise("Could not start the factory dashboard (#{inspect(reason)})")
    end
  end
end
