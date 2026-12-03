defmodule ExtFit.Perf.Support do
  @moduledoc """
  Helpers shared by `golden.exs` and `bench.exs`. Not part of the package.
  """

  alias ExtFit.Field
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
      expected = read_snapshot!(snapshot_path)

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
  definition, `unknown_N` for an unknown field, `nil` when it has no definition at all. `nil` when the fields are equal or the records are not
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

  defp field_name(%FieldData{field: nil, field_def: nil}), do: nil
  defp field_name(%FieldData{} = field), do: Field.name(field)
  defp field_name(_other), do: nil

  @doc """
  Every difference between two `ExtFit.Decode.decode/2` results, as `{record_index, label, old, new}`
  (`record_index` is `nil` outside the records).

  Records are compared by position. For `ExtFit.Record.FitData` records, fields are compared by
  position as `{field name, raw_value, value, units, value_label}` and labelled `message.field`
  (`unknown_N` for an unknown message or field); `:missing` stands for a field one side lacks.
  A field equal in those but not otherwise (`field_def`, `parent_field`) is labelled
  `message.field (other keys)` and shows only its differing keys. The other keys of a record that
  differ, including the hidden `__chunk__`, are labelled `(key)` (a changed definition message is
  `(def_mesg.global_mesg_num)` when its number differs, else `(def_mesg)`), and a record that is
  not a map `(record)`.
  A differing record count is `(record count)`, a differing status, error message, undecoded rest,
  raise or unknown result shape `(result)`. Records past the shorter side are not itemised.
  """
  def differences(old, new) do
    case first_difference(old, new) do
      nil -> []
      {:meta, old, new} -> [{nil, "(result)", old, new}]
      _record -> result_differences(old, new)
    end
  end

  defp result_differences(old, new) do
    {old_meta, old_records} = split(old)
    {new_meta, new_records} = split(new)

    meta = if old_meta === new_meta, do: [], else: [{nil, "(result)", old_meta, new_meta}]

    count =
      if length(old_records) == length(new_records),
        do: [],
        else: [{nil, "(record count)", length(old_records), length(new_records)}]

    shared =
      old_records
      |> Enum.zip(new_records)
      |> Enum.with_index()
      |> Enum.flat_map(fn {{old_record, new_record}, index} -> record_differences(index, old_record, new_record) end)

    meta ++ count ++ shared
  end

  defp record_differences(_index, old, new) when old === new, do: []

  defp record_differences(index, %FitData{fields: old_fields} = old, %FitData{fields: new_fields} = new) do
    field_differences(index, message_name(old), old_fields, new_fields) ++
      key_differences(index, %{old | fields: nil}, %{new | fields: nil})
  end

  defp record_differences(index, old, new), do: key_differences(index, old, new)

  defp key_differences(index, old, new) when is_map(old) and is_map(new) do
    {old_changes, new_changes} = changes(old, new)

    old_changes
    |> Map.merge(new_changes)
    |> Map.keys()
    |> Enum.sort()
    |> Enum.map(fn key -> key_difference(index, key, Map.get(old, key), Map.get(new, key)) end)
  end

  defp key_differences(index, old, new), do: [{index, "(record)", old, new}]

  defp key_difference(index, :def_mesg, %{global_mesg_num: old_num}, %{global_mesg_num: new_num})
       when old_num !== new_num, do: {index, "(def_mesg.global_mesg_num)", old_num, new_num}

  defp key_difference(index, key, old, new), do: {index, "(#{key})", old, new}

  defp field_differences(index, message, old, new) do
    size = max(length(old), length(new))

    old
    |> pad(size)
    |> Enum.zip(pad(new, size))
    |> Enum.flat_map(fn {old_field, new_field} ->
      old_summary = field_summary(old_field)
      new_summary = field_summary(new_field)
      name = field_name(old_field) || field_name(new_field)

      label = "#{message}.#{name}"

      cond do
        old_summary !== new_summary ->
          [{index, label, old_summary, new_summary}]

        old_field !== new_field ->
          {old_changes, new_changes} = changes(old_field, new_field)
          [{index, label <> " (other keys)", old_changes, new_changes}]

        true ->
          []
      end
    end)
  end

  defp pad(list, size), do: list ++ List.duplicate(:missing, size - length(list))

  defp field_summary(%FieldData{} = field) do
    {field_name(field), field.raw_value, field.value, field.units, field.value_label}
  end

  defp field_summary(other), do: other

  defp message_name(%FitData{def_mesg: %{mesg_type: %{name: name}}}), do: name
  defp message_name(%FitData{def_mesg: %{global_mesg_num: number}}), do: "unknown_#{number}"

  @doc "Counts `differences/2` entries per label as `{label, count}`, most frequent first, then by label."
  def summary(differences) do
    differences
    |> Enum.frequencies_by(&elem(&1, 1))
    |> Enum.sort_by(fn {label, count} -> {-count, label} end)
  end

  @doc "One report line for a `differences/2` entry of `file`: `file  index  label  old -> new`, `-` outside the records."
  def format_difference(file, {index, label, old, new}) do
    "#{file}  #{index || "-"}  #{label}  #{show(old)} -> #{show(new)}"
  end

  @doc "Bounded `inspect`; a decode result is shown as its status and record count."
  def show({:ok, records}) when is_list(records), do: "{:ok, #{length(records)} records}"

  def show({:error, message, records, rest}) when is_list(records) do
    "{:error, #{inspect(message)}, #{length(records)} records, #{inspect(rest, limit: 20)}}"
  end

  def show(term) do
    text = inspect(term, limit: 50, printable_limit: 300)
    if String.length(text) > 300, do: String.slice(text, 0, 300) <> "...", else: text
  end

  @doc "Reads the term recorded in the snapshot file `path`, raises `File.Error` naming it when unreadable."
  def read_snapshot!(path), do: path |> File.read!() |> :erlang.binary_to_term()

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
