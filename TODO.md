# TODO

Decoder is usable but there's still a lot to do!

Any help would be highly appreciated!

- **!!!!! Building .fit files from scratch and an editing API: `ExtFit.Encode` writes back decoded records (fields without kept bytes are encoded from `raw_value`)**
- Streaming out processed records
- Option of `decode/2` to decode only specific messages. Example: [{:hr}] (`stream/2` has `only:`)
- Option to decode only specific fields: Example: {nil, :avg_speed"} or {:lap, :avg_speed}
- Option to skip unknown records or fields
- Performance - unroll some of the decoding, take a look at how JSON decoders are optimized
- Helper to convert output to dataframes for usage in smart cells
- TBD: Replace all floats with Decimals? Probably not, could be done via Processor when needed
- Wrap in [burrito](https://github.com/burrito-elixir/burrito) and provide CLI
- LiveBook examples for other sports
