"""Utilities for getting an absolute URL from index_url and the URL we find on PyPI index."""

load("//python/private:envsubst.bzl", _envsubst = "envsubst")

def _get_root_directory(url):
    scheme_end = url.find("://")
    if scheme_end == -1:
        fail("Invalid URL format: '{}'".format(url))

    scheme = url[:scheme_end]
    host_end = url.find("/", scheme_end + 3)
    if host_end == -1:
        host_end = len(url)
    host = url[scheme_end + 3:host_end]

    return "{}://{}".format(scheme, host)

def _is_downloadable(url):
    """Checks if the URL would be accepted by the Bazel downloader.

    This is based on Bazel's HttpUtils::isUrlSupportedByDownloader
    """
    return url.startswith("http://") or url.startswith("https://") or url.startswith("file://")

def _absolute_url(index_url, candidate):
    """Convert into an absolute URL.

    Args:
        index_url: The index URL where the file has been found.
        candidate: The candidate URL which may be not absolute.

    Returns:
        An absolute URL
    """
    if candidate == "":
        return candidate

    if _is_downloadable(candidate):
        return candidate

    if candidate.startswith("/"):
        # absolute path
        root_directory = _get_root_directory(index_url)
        return "{}{}".format(root_directory, candidate)

    if candidate.startswith(".."):
        # relative path with up references
        candidate_parts = candidate.split("..")
        last = candidate_parts[-1]
        for _ in range(len(candidate_parts) - 1):
            index_url, _, _ = index_url.rstrip("/").rpartition("/")

        return "{}/{}".format(index_url, last.strip("/"))

    # relative path without up-references
    return "{}/{}".format(index_url.rstrip("/"), candidate)

def _with_envsubst(url, envsubst = None, getenv = None):
    if not url or not envsubst or not getenv:
        return url

    return _envsubst(url, envsubst, getenv)

def _strip_empty_path_segments(url):
    """Removes empty path segments from a URL. Does nothing for urls with no scheme.

    Public only for testing.

    Args:
        url: The url to remove empty path segments from

    Returns:
        The url with empty path segments removed and any trailing slash preserved.
        If the url had no scheme it is returned unchanged.
    """
    sep = "://"
    scheme, _, rest = url.partition(sep)
    if scheme.lower() == "file" and rest.startswith("/"):
        sep = sep + "/"
        rest = rest[1:]

    if rest == "":
        return url
    stripped = "/".join([p for p in rest.split("/") if p])
    if url.endswith("/"):
        return "{}{}{}/".format(scheme, sep, stripped)
    else:
        return "{}{}{}".format(scheme, sep, stripped)

def _resolved_absolute_url(
        index_url,
        candidate,
        *,
        envsubst = None,
        getenv = None):
    # The env vars are substituted first, because the relative candidates can
    # only be resolved against the actual URL and not against its template,
    # e.g. `${INDEX_URL:-https://pypi.org/simple}`.
    url = _absolute_url(
        _with_envsubst(index_url, envsubst, getenv),
        _with_envsubst(candidate, envsubst, getenv),
    )

    # Ensure that we strip empty path segments when making an absolute URL
    return _strip_empty_path_segments(url)

def _redact_userinfo(text):
    """Redact the user info, e.g. credentials, of the URLs in a string.

    Args:
        text: {type}`str` a URL or a string containing URLs, e.g. a
            requirement line.

    Returns:
        {type}`str` the text with `user:password@` and `user@` in the
        authority of each URL replaced with `***@`.
    """
    parts = text.split("://")
    redacted = [parts[0]]
    for part in parts[1:]:
        end = len(part)
        for sep in ["/", "?", "#", " "]:
            idx = part.find(sep)
            if idx != -1 and idx < end:
                end = idx
        _, at, host = part[:end].rpartition("@")
        if at:
            redacted.append("***@" + host + part[end:])
        else:
            redacted.append(part)

    return "://".join(redacted)

_SECRET_PARAMS = [
    "access_token",
    "api_key",
    "auth",
    "key",
    "password",
    "secret",
    "sig",
    "signature",
    "token",
]

def _strip_credentials(url):
    """Return the URL without the user info, the query and the fragment.

    It identifies an index in the lockfile facts and the PURLs without the
    credentials that an index URL may have, e.g. `user:password@` or a
    `?token=` query. The secrets that are a part of the path, e.g.
    `https://example.org/<token>/simple`, cannot be told apart from the
    path, so they are kept. It only uses string partitions, because it is
    called for each index and package page URL.

    Args:
        url: {type}`str` the URL, e.g. a resolved index URL.

    Returns:
        {type}`str` the URL without the user info, the query and the
        fragment.
    """
    url, _, _ = url.partition("#")
    url, qsep, query = url.partition("?")
    params = []
    for param in query.split("&") if query else []:
        key, eq, _ = param.partition("=")
        if key.lower() in _SECRET_PARAMS:
            param = key + eq + "***"
        params.append(param)
    query = "&".join(params)
    scheme, sep, rest = url.partition("://")
    if not sep:
        # A URL without a scheme, e.g. `user:password@host/simple`.
        scheme, rest = "", url
    authority, slash, path = rest.partition("/")

    # The user info ends at the last `@` of the authority, because the
    # password may have an unencoded `@`.
    _, at, host = authority.rpartition("@")
    if at:
        authority = host
    return scheme + sep + authority + slash + path + qsep + query

urllib = struct(
    is_absolute = _is_downloadable,
    absolute_url = _resolved_absolute_url,
    redact_userinfo = _redact_userinfo,
    strip_credentials = _strip_credentials,
    strip_empty_path_segments = _strip_empty_path_segments,
)
