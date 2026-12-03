Code.require_file("support.exs", __DIR__)

defmodule ExtFit.Perf.Bench do
  @moduledoc """
  Benchmarks `ExtFit.Decode.decode/2` with default options on each fixture in `test/support/files`
  with [Benchee](https://hexdocs.pm/benchee), reporting run time, memory and reductions per fixture.

      mix run test/perf/bench.exs -- [--only GLOB] [--time SECONDS] [--warmup SECONDS]
                                     [--save PATH [--tag TAG]] [--compare PATH]

  `--time` (default 3) and `--warmup` (default 1) are the whole seconds spent measuring run time and
  warming up per fixture; memory and reductions are measured for 1 second each. `--save` writes the
  results to `PATH` under `--tag` (default: the current UTC time), `--compare` loads the results saved
  at `PATH` (a glob matches several files) and shows them next to this run.
  """

  alias ExtFit.Perf.Support

  @default_time 3
  @default_warmup 1
  @measure_seconds 1
  @usage "usage: mix run test/perf/bench.exs -- [--only GLOB] [--time SECONDS] [--warmup SECONDS] [--save PATH [--tag TAG]] [--compare PATH]"

  def main(argv) do
    {opts, positional} =
      Support.parse_args(argv,
        only: :string,
        time: :integer,
        warmup: :integer,
        save: :string,
        tag: :string,
        compare: :string
      )

    Support.no_positional!(positional, @usage)
    if opts[:tag] && !opts[:save], do: raise(ArgumentError, "--tag needs --save\n#{@usage}")

    inputs = Map.new(Support.fixtures(opts[:only] || "*"), &{Support.name(&1), File.read!(&1)})

    Benchee.run(
      %{"decode" => fn binary -> Support.decode(binary, []) end},
      [
        inputs: inputs,
        time: Support.at_least!(opts[:time] || @default_time, 1, "--time"),
        warmup: Support.at_least!(opts[:warmup] || @default_warmup, 0, "--warmup"),
        memory_time: @measure_seconds,
        reduction_time: @measure_seconds
      ] ++ save(opts) ++ load(opts)
    )
  end

  defp save(opts) do
    case opts[:save] do
      nil -> []
      path -> [save: Map.new([path: path] ++ Keyword.take(opts, [:tag]))]
    end
  end

  defp load(opts) do
    case opts[:compare] do
      nil -> []
      path -> [load: path]
    end
  end
end

ExtFit.Perf.Bench.main(System.argv())
