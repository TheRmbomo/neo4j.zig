# Neo4j driver for Zig

###  This is NOT an official library from Neo4j.
This is a personal project. I hope it may be useful.

This library provides a client to connect to a Neo4J server over the Bolt protocol.
Bolt v5.6 is currently implemented.
This library is subject to change.

## Install

1) Add neo4j.zig as a dependency in your `build.zig.zon`:

```bash
zig fetch --save git+https://github.com/thermbomo/neo4j.zig#main
```

2) In your `build.zig`, add the `neo4j` module as a dependency

```zig
const neo4j = b.dependency("neo4j", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("neo4j", neo4j.module("neo4j"));
```

## Example

An attached example is located in `/src/example`.
It will attempt to connect to a local Neo4J server for demonstration and may be run using `zig build example`

## Future Steps

- Update to later Bolt versions
    - Either handle multiple Bolt versions or maintain a reasonably modern version, undecided
- Implement connection pooling
- Expand testing
- Expand support to other targets (Currently tested on `x86_64-linux-gnu`)
