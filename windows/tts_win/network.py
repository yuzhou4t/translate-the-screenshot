"""Bounded JSON transport with no redirects, retries, URL or response-body logging."""

import json
from urllib import error, parse, request

from .config import UserError, endpoint


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def encode(obj):
    return json.dumps(obj, separators=(",", ":"), ensure_ascii=False, allow_nan=False).encode()


def send(url, *, query=None, headers=None, body=None, timeout=30):
    base = endpoint(url)
    if query:
        base += ("/" if url.endswith("/") else "") + "?" + parse.urlencode(query)
    values = {"Accept": "application/json", "User-Agent": "TTS-Windows/0.3"}
    if body is not None:
        values["Content-Type"] = "application/json"
    values.update(headers or {})
    req = request.Request(base, data=encode(body) if body is not None else None, headers=values)
    try:
        with request.build_opener(NoRedirect).open(req, timeout=timeout) as response:
            data = response.read(16 * 1024 * 1024 + 1)
            if len(data) > 16 * 1024 * 1024:
                raise UserError("服务返回内容过大，已停止处理。")
            return json.loads(data)
    except error.HTTPError as exc:
        exc.close()
        detail = {401: "请检查登录或密钥", 403: "请检查权限或所在地区", 429: "额度不足或请求过于频繁"}
        raise UserError(f"HTTP {exc.code} · " + detail.get(exc.code, "请检查服务地址和参数")) from None
    except (OSError, error.URLError):
        raise UserError("连接失败，请检查网络、证书和服务地址。") from None
    except ValueError:
        raise UserError("服务未返回有效的 JSON。") from None
