defmodule ExtFit.Perf.Support do
  @moduledoc """
  Helpers shared by `golden.exs` and `bench.exs`. Not part of the package.
  """

  alias ExtFit.Record.FitData
  alias ExtFit.Types.FieldData

  @files_dir Path.expand("../support/files", __DIR__)

  @option_sets [
    default: [],
    no_expand: [expand_components: false],
    no_processors: [processors: []]
  ]

  @doc "Named `ExtFit.Decode.decode/2` option sets the golden snapshots cover."
  def option_sets, do: @option_sets

  @doc """
  Paths of the `.fit` fixtures under `test/support/files`, including `invalid/`, whose path
  matches `glob` at any depth (`\"Activity*\"` matches `Activity.fit`, `\"invalid/*\"` the invalid
  ones, `\"*\"` all). Raises when none match.
  """
  def fixtures(glob) do
    paths =
      @files_dir
      |> Path.join("**/" <> glob)
      |> Path.wildcard()
      |> Enum.filter(&(Path.extname(&1) == ".fit"))

    if paths == [], do: raise(ArgumentError, "no fixtures in #{@files_dir} match #{inspect(glob)}")
    paths
  end

  @doc "Returns `value` when it is an integer of at least 1, raises naming `switch` otherwise."
  def positive!(value, _switch) when is_integer(value) and value >= 1, do: value
  def positive!(value, switch), do: raise(ArgumentError, "#{switch} must be at least 1, got #{value}")

  @doc "Raises `ArgumentError` with `usage` when `positional` is not empty."
  def no_positional!([], _usage), do: :ok

  def no_positional!(positional, usage) do
    raise ArgumentError, "unexpected arguments: #{Enum.join(positional, " ")}\n#{usage}"
  end

  @doc "Writes `term` to `file`, creating its parent directory."
  def save_term!(file, term) do
    file |> Path.dirname() |> File.mkdir_p!()
    File.write!(file, :erlang.term_to_binary(term))
  end

  @doc """
  Fixture name: its path under `test/support/files` without extension, directories joined by `__`
  (`invalid__activity-filecrc`), so names are unique and usable as file names.
  """
  def name(path) do
    path |> Path.relative_to(@files_dir) |> Path.rootname(".fit") |> String.replace("/", "__")
  end

  @doc """
  `ExtFit.Decode.decode/2` that turns a raise into the plain term `{:raised, exception module, message}`,
  so it can be recorded and compared like any other result.
  """
  def decode(binary, opts) do
    ExtFit.Decode.decode(binary, opts)
  rescue
    e -> {:raised, e.__struct__, Exception.message(e)}
  end

  @doc """
  Decodes the fixture at `fixture_path` with `opts` and compares it with the term recorded in
  `snapshot_path`: `:ok` when equal, `{:mismatch, difference}` (see `first_difference/2`) when not,
  `:missing` when there is no snapshot file.
  """
  def check_snapshot(snapshot_path, fixture_path, opts) do
    if File.exists?(snapshot_path) do
      expected = snapshot_path |> File.read!() |> :erlang.binary_to_term()

      case first_difference(expected, fixture_path |> File.read!() |> decode(opts)) do
        nil -> :ok
        difference -> {:mismatch, difference}
      end
    else
      :missing
    end
  end

  @doc "Counts `check_snapshot/3` results as `{ok, failed}`: every result but `:ok` is a failure."
  def verdict(results) do
    ok = Enum.count(results, &(&1 == :ok))
    {ok, length(results) - ok}
  end

  @doc """
  Splits `argv` into `{switches, positional}`. `mix run script.exs -- args` may pass a leading `--`,
  it is dropped. Raises on switches missing from `switches`.
  """
  def parse_args(argv, switches) do
    argv = if match?(["--" | _], argv), do: tl(argv), else: argv

    case OptionParser.parse(argv, strict: switches) do
      {opts, positional, []} ->
        {opts, positional}

      {_opts, _positional, invalid} ->
        raise ArgumentError, "unknown or malformed arguments: " <> Enum.map_join(invalid, " ", &elem(&1, 0))
    end
  end

  @doc """
  Compares two `ExtFit.Decode.decode/2` results with `===` (so `1.0` differs from `1` and `-0.0` from `0.0`).

  Returns `nil` when equal, `{index, old_record, new_record}` for the first differing record
  (`:missing` when one side is shorter) or `{:meta, old, new}` when the records match but the
  status, error message or undecoded rest does not. A `{:raised, module, message}` result (see
  `decode/2`) only equals itself, otherwise the difference is `{:meta, old, new}`.
  """
  def first_difference(old, new) when old === new, do: nil
  def first_difference({:raised, _, _} = old, new), do: {:meta, old, new}
  def first_difference(old, {:raised, _, _} = new), do: {:meta, old, new}

  def first_difference(old, new) do
    with {old_meta, old_records} <- split(old),
         {new_meta, new_records} <- split(new) do
      case record_difference(old_records, new_records, 0) do
        nil -> {:meta, old_meta, new_meta}
        difference -> difference
      end
    else
      :unknown -> {:meta, old, new}
    end
  end

  defp split({:ok, records}), do: {:ok, records}
  defp split({:error, message, records, rest}), do: {{:error, message, rest}, records}
  defp split(_other), do: :unknown

  @doc """
  The keys that differ between two terms, as `{old_changes, new_changes}` maps. Keys are compared
  with `===` and include those `inspect` hides (a record's `__chunk__`). Terms that are not both
  maps are returned as they are.
  """
  def changes(%{} = old, %{} = new) do
    keys = Enum.uniq(Map.keys(old) ++ Map.keys(new))
    differing = Enum.filter(keys, &(Map.get(old, &1) !== Map.get(new, &1)))

    {Map.take(old, differing), Map.take(new, differing)}
  end

  def changes(old, new), do: {old, new}

  @doc """
  For two `ExtFit.Record.FitData` records, locates the first differing `ExtFit.Types.FieldData`:
  `{index, field_name, old_changes, new_changes}` where the changes are as in `changes/2`
  (`:missing` when one record has fewer fields) and `field_name` is the name of the field
  definition, `nil` when it has none. `nil` when the fields are equal or the records are not
  both `FitData`; `changes/2` reports their other differences.
  """
  def field_difference(%FitData{fields: old}, %FitData{fields: new}), do: field_difference(old, new, 0)
  def field_difference(_old, _new), do: nil

  defp field_difference([], [], _index), do: nil
  defp field_difference([], [new | _], index), do: {index, field_name(new), :missing, new}
  defp field_difference([old | _], [], index), do: {index, field_name(old), old, :missing}

  defp field_difference([old | olds], [new | news], index) do
    if old === new do
      field_difference(olds, news, index + 1)
    else
      {old_changes, new_changes} = changes(old, new)
      {index, field_name(old), old_changes, new_changes}
    end
  end

  defp field_name(%FieldData{field: %{name: name}}), do: name
  defp field_name(_other), do: nil

  defp record_difference([], [], _index), do: nil
  defp record_difference([], [new | _], index), do: {index, :missing, new}
  defp record_difference([old | _], [], index), do: {index, old, :missing}

  defp record_difference([old | olds], [new | news], index) do
    if old === new, do: record_difference(olds, news, index + 1), else: {index, old, new}
  end

  @doc "Median of a non-empty list of integers, rounded for an even count."
  def median(values) do
    sorted = Enum.sort(values)
    count = length(sorted)
    middle = div(count, 2)

    if rem(count, 2) == 1 do
      Enum.at(sorted, middle)
    else
      round((Enum.at(sorted, middle - 1) + Enum.at(sorted, middle)) / 2)
    end
  end
end
