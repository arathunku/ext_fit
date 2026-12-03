defmodule ExtFit.Fixtures do
  @moduledoc false

  @dir __DIR__ |> Path.join("files") |> Path.expand()

  @doc "Absolute path of the fixtures directory."
  def dir, do: @dir

  @doc "Basenames of the top-level `.fit` fixtures."
  def top_level, do: wildcard("*.fit")

  @doc "Basenames of the `.fit` fixtures in `invalid/`."
  def invalid, do: wildcard("invalid/*.fit")

  defp wildcard(pattern) do
    case @dir |> Path.join(pattern) |> Path.wildcard() |> Enum.map(&Path.basename/1) do
      [] -> raise ArgumentError, "no fixtures match #{pattern} in #{@dir}"
      files -> files
    end
  end
end
