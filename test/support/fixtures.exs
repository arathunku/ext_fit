defmodule ExtFit.Fixtures do
  @moduledoc false

  @dir __DIR__ |> Path.join("files") |> Path.expand()

  @doc "Absolute path of the fixtures directory."
  def dir, do: @dir

  @doc "Basenames of the top-level `.fit` fixtures."
  def top_level, do: @dir |> wildcard("*.fit") |> Enum.map(&Path.basename/1)

  @doc "Basenames of the `.fit` fixtures in `invalid/`."
  def invalid, do: @dir |> wildcard("invalid/*.fit") |> Enum.map(&Path.basename/1)

  @doc "Absolute paths of every `.fit` fixture, including `invalid/`."
  def paths, do: wildcard(@dir, "**/*.fit")

  @doc """
  Every fixture that `ExtFit.Decode.decode/1` returns `{:ok, records}` for, as
  `%{name: relative_path, input: binary, records: records}`. Fixtures that return an error are skipped, one that raises fails the caller.
  `opts` are the decode options.
  """
  def decoded(opts \\ []) do
    for path <- paths(),
        input = File.read!(path),
        {:ok, records} <- [ExtFit.Decode.decode(input, opts)] do
      %{name: Path.relative_to(path, @dir), input: input, records: records}
    end
  end

  @doc """
  The fixture `name` (relative to the fixtures directory) decoded with the default options, as
  `decoded/1` returns it. Raises when it doesn't decode.
  """
  def decoded!(name) do
    input = @dir |> Path.join(name) |> File.read!()

    case ExtFit.Decode.decode(input) do
      {:ok, records} -> %{name: name, input: input, records: records}
      other -> raise ArgumentError, "fixture #{name} does not decode: #{inspect(other)}"
    end
  end

  defp wildcard(dir, pattern) do
    case dir |> Path.join(pattern) |> Path.wildcard() do
      [] -> raise ArgumentError, "no fixtures match #{pattern} in #{dir}"
      files -> files
    end
  end
end
