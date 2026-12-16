# File-backed entity lists

`require 'scout/entity/list'` adds `Entity::List`, a local, file-backed set of
identifiers of a single registered Entity module. The ordinary annotated
Array remains Scout's property receiver. A list is not a new entity class.

```ruby
list = Entity::List.write('genes.tsv', %w[TP53 MYC TP53],
                          type: 'Gene', format: 'Associated Gene Name',
                          annotations: {namespace: 'Hsa'}) # if Gene declares namespace
list.info(limit: 10)
list.each_id { |id| puts id }
list.each_batch(1000) { |entities| ... }
genes = list.load # explicitly materialize a native annotated Array

other = Entity::List.new('other.tsv')
shared = Entity::List.set_operation('shared.tsv', list, other, 'intersection')
```

The named module must already be registered in the current process. The
qualified module name, identifier format and collection-wide annotations form
the identity; set operations reject different identities. Translate explicitly
before combining identifiers in incompatible formats or namespaces. A list has
sorted unique identifiers, not an ordered/ranked vector; empty sets are valid.
Annotations must be declared by the module and scalar JSON values. If an entity
uses per-member annotations, keep those in a TSV/map instead.

The representation is a native `:list` TSV with a `Member` column containing
`1` and a JSON identity comment before the column header. The complete file is
portable and can be copied into Research evidence. A native `TSV.open` can read
the key and member column, but use `Entity::List` to recover the complete typed
identity (including explicit role and annotations). Do not use the single-row
`Annotation.tsv(array)` format to persist large sets. Other TSV transformations
may discard the identity comment and do not automatically produce a typed list.

Create from any header-marked TSV field:

```ruby
list = Entity::List.from_tsv('positive.tsv', 'activity.tsv', field: ':key',
  type: 'Gene', where: [{field: 'Score', op: 'gt', value: 0}])
```

`type` defaults to the module registered by `Entity.formats[field]`. An explicit
module can supply a scientific role without globally re-registering the format.
`:key` denotes the actual key field; other fields use exact header names. The
scan extracts observed identifiers from **physical records**; repeated scalar
keys are not collapsed to a last-wins materialized TSV. Double fields contribute
all nonempty members. Ambiguous flat fields and malformed single tables are
rejected; `source_type` can explicitly override source interpretation. Optional
`where` predicates are ANDed, and currently require scalar sources. Operators
are `present`, `missing`, `eq`, `ne`, `gt`, `ge`, `lt`, `le`. The threshold's
type determines the comparison for all six comparison operators: a finite
number uses the existing floating-point numeric conversion, and a nonempty
string uses exact equality or lexical ordering of the original cell text.
For example, `eq` with `0` matches `0.0`, but `eq` with `'0'` does not;
`gt` with `2` matches `10`, while `gt` with `'2'` does not. Lexical ordering
also works for consistently formatted ISO dates. Missing never means zero
and fails all comparisons (including `ne`). Invalid numeric data raises an
error rather than being coerced. `present` and `missing` take no value.

**Compatibility:** ordering predicates previously converted numeric strings
to numbers. Pass a number, not a quoted numeric string, to retain numeric
ordering. This is not a full TSV query language.

List creation uses GNU sort with a 16 MiB working-memory target and local spill
files. Set operations merge sorted streams; neither requires a materialized
Ruby array of all identifiers. `info` scans to count members but retains only a
bounded preview. Individual property algorithms can still require whole-list
memory; `each_batch` is only appropriate for properties that are batch invariant.

`Entity::List.path(root, 'Gene/experiment/shared')` gives the conventional
`Gene/experiment/shared.tsv` under an explicitly supplied root. The library
accepts local filesystem paths, does not impose a global store, and does not
perform application authorization. Callers must authorize their source and
destination paths. Publishing is exclusive and atomic on a local filesystem
supporting hard links, with temporary files removed on failure. `replace: true`
is explicit and intended for private job artifacts, not historical evidence.
The original `KnowledgeBase` list API and old annotation serialization are
unchanged. No migration of historical lists is performed implicitly.

A scalar map can carry the same identity in a `# entity-map: <JSON>` comment
before its column header. Extracting that map's key preserves the declared
identity, rather than silently reinterpreting it using the format registry.
