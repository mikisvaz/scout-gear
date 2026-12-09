# TSV source interpretation and result types

A Scout TSV metadata line uses `#` to separate option pairs:

```text
#: :type=:single#:cast=:to_f#:namespace=My Scientific Project
```

Spaces may occur inside values; they are not option separators.
`IndiferentHash.string2hash` continues to use its original grammar. Invalid
**effective** TSV types fail with `ParameterException`, rather than producing
nil rows. `TSV.parse_header` remains a header-inspection operation and may
report an invalid declaration without materializing it.

## Conversion versus interpretation

`type` selects the result representation. `source_type` selects how the
physical records are read, independently of their declared `:type`.
Without `source_type`, `TSV.open` retains its existing behavior: interpret
the declared source type, then convert to the requested result type. For
an unannotated source, use the requested type as its interpretation, or
native defaults when neither is specified.

```ruby
# Valid scalar TSV: wrap each scalar in a double value.
TSV.open(path, type: :double)

# Incorrectly declared :single TSV containing multiple physical columns:
# interpret the records as list and return a list TSV.
TSV.open(path, source_type: :list)

# Interpret as list, then convert the resulting scalars to double.
TSV.open(path, source_type: :list, type: :double)
```

An explicit `source_type` also supplies the result type when `type` is
omitted. This is intentionally different from a conversion of an already
parsed table. E.g. interpreting a physical `a|b` value as `double` splits
it, whereas converting a `list` scalar to `double` retains `a|b` as one
in-memory value. Note that the native on-disk double format itself uses
`|` as the default subvalue separator; the latter cannot necessarily be
serialized and reopened losslessly without a suitable separator/encoding.

`source_type` is also supported by `TSV.parse` and `TSV::Parser#traverse`.
`TSV.open(parser, options)` keeps explicit caller options, rather than
replacing them with parser metadata. The parser's original header options
are not changed by an interpretation override.

An explicit valid `source_type` may override an invalid declared type;
this is not automatic header repair. It cannot recover other metadata
options that a malformed header may have swallowed. Otherwise malformed
types fail before row materialization. The `array`, `line` and `matrix`
raw traversal modes remain available.

The native parser still provides the established field/key selection,
casting, duplicate-key policy, and compression handling via `Open.open`.
`source_type` does not alter those defaults. For header-only inspection,
use `TSV.parse_header(path)` or `TSV.parse_options(path)`. These read the
leading header and first record, not the complete table. `TSV.open`,
`TSV::Parser` and `Open.open` support the native stream pipeline; no source
file or header needs to be rewritten to reinterpret its type.
