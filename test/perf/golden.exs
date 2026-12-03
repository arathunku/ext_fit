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
  """

  alias ExtFit.Perf.Support

  @default_dir "tmp/golden"
  @usage "usage: mix run test/perf/golden.exs -- record|check [DIR] [--only GLOB]"

  def main(argv) do
    {opts, positional} = Support.parse_args(argv, only: :string)

    case positional do
      ["record" | dir] -> record(dir(dir), Support.fixtures(opts[:only] || "*"))
      ["check" | dir] -> check(dir(dir), Support.fixtures(opts[:only] || "*"))
      _other -> raise ArgumentError, @usage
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
        label = "#{Support.name(path)}.#{set}"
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
    IO.puts("  old: #{show(old)}")
    IO.puts("  new: #{show(new)}")
  end

  defp show({:ok, records}) when is_list(records), do: "{:ok, #{length(records)} records}"

  defp show({:error, message, records, rest}) when is_list(records) do
    "{:error, #{inspect(message)}, #{length(records)} records, #{inspect(rest, limit: 20)}}"
  end

  defp show(term), do: inspect(term, limit: 50, printable_limit: 300)

  defp decode(path, opts), do: path |> File.read!() |> Support.decode(opts)

  defp snapshot_path(dir, path, set), do: Path.join(dir, "#{Support.name(path)}.#{set}.etf")
end

ExtFit.Perf.Golden.main(System.argv())
