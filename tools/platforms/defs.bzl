"""Platform selection for tools distributed as one archive per OS and architecture."""

def select_tool(tool, target, platforms):
    """Selects a target from the matching @<tool>_<platform> repository.

    Args:
      tool: Repository prefix, e.g. "graalvm".
      target: Name of the target in each archive.
      platforms: Names of the supported config_settings in //tools/platforms.

    Returns:
      A select expression for an alias's actual attribute.
    """
    return select(
        {
            "//tools/platforms:{}".format(platform): "@{}_{}//:{}".format(tool, platform, target)
            for platform in platforms
        },
        no_match_error = "{} is available on {}.".format(tool, ", ".join(platforms)),
    )
