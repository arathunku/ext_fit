Code.require_file("support.exs", __DIR__)

defmodule ExtFit.Perf.Golden do
  @moduledoc """
  Golden snapshots of `ExtFit.Decode.decode/2`, to prove a refactor leaves decoded output identical.

      mix run test/perf/golden.exs -- record [DIR] [--only GLOB]
      mix run test/perf/golden.exs -- check [DIR] [--only GLOB]

  `record` writes `DIR/<fixture>.<option set>.etf` for each fixture in `test/support/files` (including
  `invalid/`, named like `invalid__activity-filecrc`) and each of `ExtFit.Perf.Support.option_sets/0`.
  A decode that raises is recorded as `{:raised, exception module, message}`. `check` decodes again,
  compares with `===` and exits non-zero on any mismatch or missing snapshot. `DIR` defaults to
  `tmp/golden`. `GLOB` matches at any depth, for example `--only 'invalid/*'`.

      mix run test/perf/golden.exs -- diff OLD_DIR [NEW_DIR] [--only GLOB] [--group]

  `diff` lists every difference between the snapshots in `OLD_DIR` and the snapshots in `NEW_DIR`, or
  the fixtures decoded now, one line per difference (`file.set  record_index  message.field  old -> new`,
  see `ExtFit.Perf.Support.differences/2`), then per file a count grouped by label, and a total. `--group`
  prints only the counts. It exits 0 whatever the differences, and non-zero on an unreadable or missing snapshot.
  """

  alias ExtFit.Perf.Support

  @default_dir "tmp/golden"
  @usage "usage: mix run test/perf/golden.exs -- record|check [DIR] [--only GLOB] | diff OLD_DIR [NEW_DIR] [--only GLOB] [--group]"

  def main(argv) do
    {opts, positional} = Support.parse_args(argv, only: :string, group: :boolean)

    case positional do
      ["record" | dir] ->
        record(dir(dir), Support.fixtures(opts[:only] || "*"))

      ["check" | dir] ->
        check(dir(dir), Support.fixtures(opts[:only] || "*"))

      ["diff", old_dir | new_dir] when length(new_dir) <= 1 ->
        diff(old_dir, List.first(new_dir), Support.fixtures(opts[:only] || "*"), opts[:group])

      _other ->
        raise ArgumentError, @usage
    end
  end

  defp dir([]), do: @default_dir
  defp dir([dir]), do: dir
  defp dir(_other), do: raise(ArgumentError, @usage)

  defp record(dir, fixtures) do
    File.mkdir_p!(dir)

    snapshots =
      for path <- fixtures, {set, opts} <- Support.option_sets() do
        File.write!(snapshot_path(dir, path, set), :erlang.term_to_binary(decode(path, opts), [:compressed]))
      end

    IO.puts("recorded #{length(snapshots)} snapshots in #{dir}")
  end

  defp check(dir, fixtures) do
    results =
      for path <- fixtures, {set, opts} <- Support.option_sets() do
        label = label(path, set)
        snapshot = snapshot_path(dir, path, set)

        result = Support.check_snapshot(snapshot, path, opts)
        report(label, snapshot, result)
        result
      end

    {ok, failed} = Support.verdict(results)
    IO.puts("#{ok} OK, #{failed} failed")
    if failed > 0, do: System.halt(1)
  end

  defp report(label, _snapshot, :ok), do: IO.puts("OK       #{label}")
  defp report(label, snapshot, :missing), do: IO.puts("MISSING  #{label} (#{snapshot})")

  defp report(label, _snapshot, {:mismatch, {:meta, old, new}}) do
    IO.puts("MISMATCH #{label}: status, error, undecoded rest or raise differ")
    show_pair(old, new)
  end

  defp report(label, _snapshot, {:mismatch, {index, old, new}}) do
    IO.puts("MISMATCH #{label}: first differing record is #{index}")

    case Support.field_difference(old, new) do
      nil ->
        {old_changes, new_changes} = Support.changes(old, new)
        show_pair(old_changes, new_changes)

      {field_index, field_name, old_field, new_field} ->
        IO.puts("  first differing field: #{field_index} (#{inspect(field_name)})")
        show_pair(old_field, new_field)
    end
  end

  defp show_pair(old, new) do
    IO.puts("  old: #{Support.show(old)}")
    IO.puts("  new: #{Support.show(new)}")
  end

  defp diff(old_dir, new_dir, fixtures, group_only?) do
    counts =
      for path <- fixtures, {set, opts} <- Support.option_sets() do
        label = label(path, set)
        old = Support.read_snapshot!(snapshot_path(old_dir, path, set))

        new =
          if new_dir, do: Support.read_snapshot!(snapshot_path(new_dir, path, set)), else: decode(path, opts)

        differences = Support.differences(old, new)
        report_differences(label, differences, group_only?)
        length(differences)
      end

    IO.puts("#{Enum.sum(counts)} differences in #{Enum.count(counts, &(&1 > 0))} of #{length(counts)} snapshots")
  end

  defp report_differences(_label, [], _group_only?), do: :ok

  defp report_differences(label, differences, group_only?) do
    if !group_only?, do: Enum.each(differences, &IO.puts(Support.format_difference(label, &1)))

    IO.puts("#{label}: #{length(differences)} differences")
    Enum.each(Support.summary(differences), fn {group, count} -> IO.puts("  #{count}  #{group}") end)
  end

  defp decode(path, opts), do: path |> File.read!() |> Support.decode(opts)

  defp label(path, set), do: "#{Support.name(path)}.#{set}"

  defp snapshot_path(dir, path, set), do: Path.join(dir, "#{Support.name(path)}.#{set}.etf")
end

ExtFit.Perf.Golden.main(System.argv())
