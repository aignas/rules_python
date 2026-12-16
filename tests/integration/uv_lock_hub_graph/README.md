# uv.lock hub graph

The hub of a `uv.lock` file has the dependency graph, so that the graph is
known without fetching the wheel repositories and `bazel cquery` only fetches
the wheels for the target platform. See `../uv_lock_hub_graph_test.py`.
