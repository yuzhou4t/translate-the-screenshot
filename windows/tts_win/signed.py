"""Sign exactly the bytes sent to Tencent/Volcengine, with a separate image policy."""

import base64
import datetime as dt
import hashlib
import hmac
import json
from urllib.parse import urlencode, urlsplit

from usage_history import atomic_json

from .config import UserError, VOLC
from .network import encode
from .storage import exclusive


def sha(data):
    return hashlib.sha256(data).hexdigest()


def signature(key, path, message):
    for part in path:
        key = hmac.digest(key, part.encode(), "sha256")
    return hmac.new(key, message.encode(), "sha256").hexdigest()


def tencent(profile, key, text, src, dst, send, now):
    host = urlsplit(profile.endpoint).netloc
    languages = {"zh-CN": "zh", "zh-TW": "zh-TW"}
    payload = {
        "SourceText": text,
        "Source": languages.get(src, src),
        "Target": languages.get(dst, dst),
        "ProjectId": 0,
    }
    content = "application/json; charset=utf-8"
    signed = "content-type;host"
    canonical = "\n".join(
        ("POST", "/", "", f"content-type:{content}\nhost:{host}\n", signed, sha(encode(payload)))
    )
    path = [now.strftime("%Y-%m-%d"), "tmt", "tc3_request"]
    scope = "/".join(path)
    timestamp = str(int(now.timestamp()))
    message = "\n".join(("TC3-HMAC-SHA256", timestamp, scope, sha(canonical.encode())))
    digest = signature(("TC3" + key).encode(), path, message)
    headers = {
        "Content-Type": content,
        "Host": host,
        "X-TC-Action": "TextTranslate",
        "X-TC-Version": "2018-03-21",
        "X-TC-Timestamp": timestamp,
        "X-TC-Region": profile.region,
        "Authorization": f"TC3-HMAC-SHA256 Credential={profile.identifier}/{scope}, SignedHeaders={signed}, Signature={digest}",
    }
    return send(profile.endpoint, headers=headers, body=payload, timeout=profile.timeout)["Response"][
        "TargetText"
    ]


def volc_language(lang):
    return {"zh-CN": "zh", "zh-TW": "zh-Hant"}.get(lang, lang)


def volcano(profile, key, action, body, send, now=None):
    now = now or dt.datetime.now(dt.timezone.utc)
    dates = {"TranslateText": "2020-06-01", "TranslateImage": "2020-07-01", "GetUsage": "2025-03-01"}
    usage = action == "GetUsage"
    url = profile.endpoint if action == "TranslateText" else VOLC
    query = {"Action": action, "Version": dates[action]}
    timestamp = now.strftime("%Y%m%dT%H%M%SZ")
    digest = sha(encode(body))
    signed = {} if usage else {"content-type": "application/json"}
    signed.update({"host": urlsplit(url).netloc, "x-content-sha256": digest, "x-date": timestamp})
    names = ";".join(signed)
    canonical = "\n".join(
        ("POST", "/", urlencode(query), "".join(f"{k}:{v}\n" for k, v in signed.items()), names, digest)
    )
    region = "cn-beijing" if usage else profile.region
    path = [timestamp[:8], region, "translate", "request"]
    scope = "/".join(path)
    msg = "\n".join(("HMAC-SHA256", timestamp, scope, sha(canonical.encode())))
    sig = signature(key.encode(), path, msg)
    headers = {k.title(): v for k, v in signed.items()}
    if usage:
        headers["Content-Type"] = "application/json; charset=UTF-8"
    headers["Authorization"] = (
        f"HMAC-SHA256 Credential={profile.identifier}/{scope}, SignedHeaders={names}, Signature={sig}"
    )
    result = send(url + "/", query=query, headers=headers, body=body, timeout=profile.timeout)
    if not isinstance(result, dict) or result.get("ResponseMetadata", {}).get("Error"):
        raise UserError("火山翻译未成功，请检查凭据、服务开通情况和用量。")
    return result


def image_count(folder, today):
    file = folder / "volc-image.json"
    if not file.exists():
        return 0
    try:
        state = json.loads(file.read_bytes())
        if type(state["count"]) is not int or state["count"] < 0:
            raise ValueError
        return state["count"] if state["month"] == today.strftime("%Y-%m") else 0
    except (ValueError, TypeError, KeyError):
        raise UserError("本机计数损坏，已阻止上传。") from None


def submit_image(settings, vault, image, target, send, check, clock=dt.date.today):
    """One submission at most. Failed responses still consume the reservation."""
    if not settings["upload"]:
        raise UserError("未授权上传完整截图。")
    target = volc_language(target)
    if (
        target
        not in (
            "af bg bn bs cs da de el en es et fi fr he hi hr id it ja ka km kn ko lt lv mk ml mn "
            "mr ms my nl no pl pt ro ru sk sl sv ta te th tl tr uk zh zh-Hant"
        ).split()
    ):
        raise UserError("火山图片翻译不支持此目标语言。")
    if not image or len(image) > 4_000_000:
        raise UserError("图片为空或超过火山大小限制。")
    profile, key = settings.profile("volcengine"), vault.read("volcengine")
    if not profile.identifier or not key:
        raise UserError("请先配置火山翻译的 AccessKey ID 和 Secret Access Key。")
    today = clock()
    with exclusive(settings.folder / "volc-image.lock"):
        check()
        local = image_count(settings.folder, today)
        if local >= 100:
            raise UserError("本月已达到 100 次上限。")
        usage = volcano(
            profile,
            key,
            "GetUsage",
            {"Service": "image", "From": int(today.strftime("%Y%m01")), "To": int(today.strftime("%Y%m%d"))},
            send,
        )
        try:
            points = usage["Result"]["Points"]
            if not isinstance(points, list) or any(
                type(row["Value"]) is not int or row["Value"] < 0 for row in points
            ):
                raise ValueError
            count = max(local, sum(row["Value"] for row in points))
        except (KeyError, ValueError, TypeError):
            raise UserError("无法确认火山账号用量，已阻止上传。") from None
        check()
        if clock() != today or not settings["upload"]:
            raise UserError("日期或授权已变更，已取消上传。")
        atomic_json(
            settings.folder / "volc-image.json",
            {"month": today.strftime("%Y-%m"), "count": min(100, count + 1)},
        )
        if count >= 100:
            raise UserError("本月已达到 100 次上限。")
        result = volcano(
            profile,
            key,
            "TranslateImage",
            {"Image": base64.b64encode(image).decode(), "TargetLanguage": target},
            send,
        )
        try:
            return (
                base64.b64decode(result["Image"], validate=True),
                "\n".join(b["Text"] for b in result.get("TextBlocks", []) if b.get("Text")),
            )
        except (KeyError, ValueError, TypeError):
            raise UserError("火山未返回有效图片。请求已计入本月用量。") from None
