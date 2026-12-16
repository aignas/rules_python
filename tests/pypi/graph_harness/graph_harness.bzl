"""The golden tests of the dependency graphs of the hubs, see README.md."""

load("@bazel_skylib//rules:diff_test.bzl", "diff_test")
load("@graph_harness_cases//:cases.bzl", "HUBS")
load("//python:py_binary.bzl", "py_binary")

_HUB_PREFIX = "graph_harness_"

def graph_harness_tests(name):
    """Create a golden test for the graph of each hub and the update target.

    The hub `graph_harness_<case>` is compared to `cases/<case>/graph.txt`.

    Args:
        name: {type}`str` the name of the `test_suite`.
    """
    tests = []
    update_args = []
    update_data = []
    for hub in HUBS:
        case = hub.removeprefix(_HUB_PREFIX)
        graph = "_{}_graph".format(case)
        native.genrule(
            name = graph,
            srcs = ["@graph_harness_cases//:" + hub],
            outs = [graph + ".txt"],
            cmd = "$(execpath :normalize_graph) $< $@",
            tools = [":normalize_graph"],
        )
        golden = "cases/{}/graph.txt".format(case)
        diff_test(
            name = case + "_test",
            file1 = golden,
            file2 = graph,
            failure_message = (
                "Update the golden files with: " +
                "bazel run //tests/pypi/graph_harness:update"
            ),
        )
        tests.append(case + "_test")
        update_data.append(graph)
        update_args.append("$(rootpath {})".format(graph))
        update_args.append("{}/{}".format(native.package_name(), golden))

    py_binary(
        name = "update",
        srcs = ["update_goldens.py"],
        main = "update_goldens.py",
        args = update_args,
        data = update_data,
    )

    native.test_suite(
        name = name,
        tests = tests,
    )
