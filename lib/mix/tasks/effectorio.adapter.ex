defmodule Mix.Tasks.Effectorio.Adapter do
  use Mix.Task
  @shortdoc "Run one JSON-encoded EYG request from stdin (operator-configured)"

  def run(args) do
    Mix.Task.run("app.start", ["--no-compile"])
    IO.binwrite(Effectorio.Eyg.AdapterStdio.reply(args))
  end
end
