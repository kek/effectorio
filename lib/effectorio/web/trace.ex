defmodule Effectorio.Web.Trace do
  @moduledoc false

  @limit 128 * 1024

  def preview(directory) when is_binary(directory) do
    root = Path.expand(System.get_env("FACTORIO_EYG_ARTIFACT_ROOT", "tmp/factorio-eyg"))
    dir = Path.expand(directory)
    trace = Path.join(dir, "trace.jsonl")

    with true <-
           Path.dirname(dir) == root and Regex.match?(~r/\A[0-9a-f]{32}\z/, Path.basename(dir)),
         {:ok, %{type: :directory}} <- File.lstat(dir),
         {:ok, %{type: :regular}} <- File.lstat(trace),
         {:ok, file} <- File.open(trace, [:read, :binary]) do
      try do
        case IO.binread(file, @limit + 1) do
          text when is_binary(text) and byte_size(text) <= @limit ->
            {:ok, String.replace_invalid(text), false}

          text when is_binary(text) ->
            {:ok, text |> binary_part(0, @limit) |> String.replace_invalid(), true}

          _ ->
            :unavailable
        end
      after
        File.close(file)
      end
    else
      _ -> :unavailable
    end
  end

  def preview(_), do: :unavailable
end
