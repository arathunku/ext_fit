Code.require_file("support.exs", __DIR__)

defmodule ExtFit.Perf.Bench do
  @moduledoc """
  Times `ExtFit.Decode.decode/2` with default options on each fixture in `test/support/files`.

      mix run test/perf/bench.exs -- [--runs N] [--only GLOB] [--save FILE] [--compare FILE]

  Each fixture gets one warmup decode, then `--runs` (default 5) timed ones. Prints the median and
  minimum per fixture and the sum of medians. `--save` writes the results, `--compare` prints them
  against a file written by `--save` (speedup is old median over new median).
  """

  alias ExtFit.Perf.Support

  @default_runs 5
  @usage "usage: mix run test/perf/bench.exs -- [--runs N] [--only GLOB] [--save FILE] [--compare FILE]"

  def main(argv) do
    {opts, positional} = Support.parse_args(argv, runs: :integer, only: :string, save: :string, compare: :string)
    Support.no_positional!(positional, @usage)
    runs = Support.positive!(opts[:runs] || @default_runs, "--runs")
    saved = opts[:compare] && opts[:compare] |> File.read!() |> :erlang.binary_to_term()

    results =
      Map.new(Support.fixtures(opts[:only] || "*"), fn path ->
        {Support.name(path), measure(File.read!(path), runs)}
      end)

    print(results)
    if opts[:save], do: Support.save_term!(opts[:save], results)
    if saved, do: compare(results, saved)
  end

  defp measure(binary, runs) do
    Support.decode(binary, [])
    times = for _run <- 1..runs, do: elem(:timer.tc(fn -> Support.decode(binary, []) end), 0)

    %{median: Support.median(times), min: Enum.min(times)}
  end

  defp print(results) do
    row("fixture", ["median ms", "min ms"])

    for {name, %{median: median, min: min}} <- Enum.sort(results) do
      row(name, [ms(median), ms(min)])
    end

    row("total (sum of medians)", [ms(total(results))])
  end

  defp compare(results, saved) do
    common = results |> Map.keys() |> Enum.filter(&Map.has_key?(saved, &1)) |> Enum.sort()
    IO.puts("")
    row("fixture", ["old ms", "new ms", "speedup"])

    for name <- common do
      compare_row(name, saved[name].median, results[name].median)
    end

    compare_row("total (sum of medians)", total(Map.take(saved, common)), total(Map.take(results, common)))

    skipped = Enum.sort((Map.keys(results) -- common) ++ (Map.keys(saved) -- common))
    if skipped != [], do: IO.puts("not in both runs: #{Enum.join(skipped, ", ")}")
  end

  defp total(results), do: results |> Map.values() |> Enum.map(& &1.median) |> Enum.sum()

  defp ms(microseconds), do: :erlang.float_to_binary(microseconds / 1000, decimals: 2)

  defp ratio(old, new), do: :erlang.float_to_binary(old / max(new, 1), decimals: 2) <> "x"

  defp compare_row(label, old, new), do: row(label, [ms(old), ms(new), ratio(old, new)])

  defp row(label, cells) do
    IO.puts(String.pad_trailing(label, 55) <> Enum.map_join(cells, &String.pad_leading(&1, 11)))
  end
end

ExtFit.Perf.Bench.main(System.argv())
