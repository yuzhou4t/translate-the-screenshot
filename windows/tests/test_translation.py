import datetime as dt
from dataclasses import replace
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from tts_win import offline
from tts_win.cli import codex_translate
from tts_win.config import Profile, Settings, UserError, Vault, endpoint, error_text, VOLC, SERVICES
from tts_win.signed import image_count, submit_image
from tts_win.translation import Cancellation, Cancelled, Translator, catalog, chat_address, detect, validate


class MemoryCrypto:
    @staticmethod
    def CryptProtectData(raw, *_):
        return raw[::-1]

    @staticmethod
    def CryptUnprotectData(raw, *_):
        return "", raw[::-1]


class TestCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.settings = Settings(self.folder)
        self.vault = Vault(self.folder, MemoryCrypto)
        self.send = Mock()
        self.engine = Translator(self.settings, self.vault, self.send)
        self.token = Cancellation()

    def run_text(self, text="Hello World", src="auto", dst="zh-CN", mode="fast", **kw):
        return self.engine.translate(text, src, dst, mode, self.token, **kw)


class Providers(TestCase):
    def test_keys_remain_when_blank_and_delete_is_explicit(self):
        self.vault.save("openai", "test-value")
        self.vault.save("openai", " ")
        self.vault.delete("openai", confirmed=False)
        self.assertEqual(self.vault.read("openai"), "test-value")
        self.settings.save_profile("openai", Profile.default("openai"))
        for file in self.folder.rglob("*"):
            if file.is_file():
                self.assertNotIn(b"test-value", file.read_bytes())
        self.vault.delete("openai", confirmed=True)
        self.assertFalse(self.vault.has("openai"))

    @unittest.skipUnless(os.name == "nt", "Windows DPAPI")
    def test_real_windows_vault(self):
        self.vault = Vault(self.folder)
        self.test_keys_remain_when_blank_and_delete_is_explicit()

    def test_addresses(self):
        self.assertEqual(chat_address("https://example.org"), "https://example.org/v1/chat/completions")
        self.assertEqual(
            chat_address("http://127.0.0.1:3000/v1/"), "http://127.0.0.1:3000/v1/chat/completions"
        )
        for url in [
            "http://example.com",
            "file:///etc",
            "https://user:secret@host",
            "https://host/?key=secret",
            "https://host/ a",
        ]:
            with self.assertRaises(UserError):
                endpoint(url)
        self.assertNotIn("secret", error_text(ValueError("secret")))

    def test_my_memory_directions_and_special_characters(self):
        self.send.return_value = {"responseStatus": "200", "responseData": {"translatedText": "中译文"}}
        self.assertEqual(self.run_text("C++ with spaces").text, "中译文")
        self.assertEqual(
            self.send.call_args.kwargs["query"], {"q": "C++ with spaces", "langpair": "en|zh-CN"}
        )
        self.run_text("你好", dst="en")
        self.assertEqual(self.send.call_args.kwargs["query"]["langpair"], "zh-CN|en")
        self.run_text("你好", src="ja", dst="en")
        self.assertEqual(self.send.call_args.kwargs["query"]["langpair"], "ja|en")
        self.assertEqual(detect("한국어"), "ko")
        self.assertEqual(detect("日本語です"), "ja")

    def test_same_language_and_byte_limit(self):
        self.assertEqual(self.run_text("简体中文").text, "简体中文")
        with self.assertRaisesRegex(UserError, "500"):
            self.run_text("中" * 167, dst="en")
        self.send.assert_not_called()
        self.send.return_value = {"responseStatus": 200, "responseData": {"translatedText": "Yes"}}
        self.run_text("中" * 166 + "ab", dst="en")
        self.send.assert_called_once()

    def test_fallback_once_and_no_connection_test_fallback(self):
        self.settings.update(primary="openai", backup="mymemory")
        self.vault.save("openai", "fake")
        self.send.side_effect = [
            UserError("unavailable"),
            {"responseStatus": 200, "responseData": {"translatedText": "你好"}},
        ]
        self.assertEqual(self.run_text().provider, "mymemory")
        self.assertEqual(self.send.call_count, 2)
        self.send.reset_mock(side_effect=True)
        self.send.side_effect = UserError("unavailable")
        with self.assertRaises(UserError):
            self.run_text(once="openai")
        self.send.assert_called_once()

    def test_cancellation_stops_fallback(self):
        self.settings.update(backup="deepseek")
        self.vault.save("deepseek", "fake")

        def stop(*args, **kwargs):
            self.token.cancel()
            raise UserError("timeout")

        self.send.side_effect = stop
        with self.assertRaises(Cancelled):
            self.run_text()
        self.send.assert_called_once()

    def test_invalid_model_output(self):
        with self.assertRaises(UserError):
            validate("A good day today", "A good day today", "zh-CN", "fast")
        self.assertEqual(validate("OpenAI", "OpenAI", "zh-CN", "fast"), "OpenAI")
        self.assertEqual(validate("The best time", "The best time", "zh-CN", "cleanup"), "The best time")

    def test_all_network_protocols(self):
        chat = {"choices": [{"message": {"content": "你好"}}]}
        responses = {
            "openai": chat,
            "glm": chat,
            "siliconflow": chat,
            "deepseek": chat,
            "gemini": {"candidates": [{"content": {"parts": [{"text": "你好"}]}}]},
            "deepl": {"translations": [{"text": "你好"}]},
            "google": {"data": {"translations": [{"translatedText": "你好"}]}},
            "bing": [{"translations": [{"text": "你好"}]}],
            "baidu": {"trans_result": [{"dst": "你好"}]},
            "tencent": {"Response": {"TargetText": "你好"}},
            "volcengine": {"TranslationList": [{"Translation": "你好"}]},
        }
        self.assertEqual(set(responses), set(SERVICES) - {"local", "codex", "mymemory"})
        for name, response in responses.items():
            with self.subTest(name=name):
                self.send.return_value = response
                p = replace(Profile.default(name), identifier="test")
                result = self.run_text(once=name, profile=p, key="example")
                self.assertEqual(result.text, "你好")
                self.assertNotIn("example", self.send.call_args.args[0])
                if name in ("tencent", "volcengine"):
                    self.assertIn("Signature=", self.send.call_args.kwargs["headers"]["Authorization"])

    def test_cleanup_requires_ai(self):
        with self.assertRaisesRegex(UserError, "AI"):
            self.run_text(mode="cleanup")
        self.send.assert_not_called()
        self.settings.update(backup="gemini")
        self.vault.save("gemini", "some")
        self.send.return_value = {"candidates": [{"content": {"parts": [{"text": "Hello World"}]}}]}
        self.assertEqual(self.run_text(mode="cleanup").text, "Hello World")
        self.assertIn("Do not translate", str(self.send.call_args.kwargs))

    def test_discovery(self):
        self.send.return_value = {"data": [{"id": v} for v in ("gpt-x", "gpt-x", "gpt-x-tts", "image")]}
        self.assertEqual(catalog("openai", Profile.default("openai"), "fake", self.send), ["gpt-x"])
        self.assertTrue(self.send.call_args.args[0].endswith("/v1/models"))
        self.send.return_value = {
            "models": [
                {"name": "models/first", "supportedGenerationMethods": ["generateContent"]},
                {"name": "models/no"},
            ]
        }
        self.assertEqual(catalog("gemini", Profile.default("gemini"), "fake", self.send), ["first"])

    def test_codex_only_returns_matching_turn(self):
        with patch("tts_win.cli.codex_session") as make:
            cli = make.return_value.__enter__.return_value
            cli.call.side_effect = [{"thread": {"id": "a"}}, {"turn": {"id": "b"}}]
            cli.next.side_effect = [
                {
                    "method": "item/completed",
                    "params": {
                        "threadId": "a",
                        "turnId": "b",
                        "item": {"type": "agentMessage", "text": json.dumps({"output": "OK"})},
                    },
                },
                {
                    "method": "item/completed",
                    "params": {
                        "threadId": "a",
                        "turnId": "stale",
                        "item": {"type": "agentMessage", "text": json.dumps({"output": "stale"})},
                    },
                },
                {
                    "method": "turn/completed",
                    "params": {"threadId": "a", "turn": {"id": "b", "status": "completed"}},
                },
            ]
            self.assertEqual(codex_translate("translate", "x", "model", 5, self.token), "OK")
            self.assertTrue(cli.call.call_args_list[0].args[1]["ephemeral"])

    def test_offline_never_sends_on_missing_pack(self):
        self.settings.update(backup="mymemory")
        with self.assertRaisesRegex(UserError, "语言包"):
            self.run_text(local_only=True)
        self.send.assert_not_called()
        invalid = self.folder / "bad.zip"
        invalid.write_bytes(b"bad")
        with self.assertRaisesRegex(UserError, "校验"):
            offline.install(self.folder, "en_zh", invalid)
        self.assertFalse(offline.installed(self.folder, "en_zh"))

    @unittest.skipUnless(os.getenv("TTS_TEST_PACKS"), "optional official model fixtures")
    def test_installed_real_language_packs(self):
        for pair, (_, version, _, _) in offline.PACKS.items():
            archive = Path(os.environ["TTS_TEST_PACKS"]) / f"{pair}-{version}.argosmodel"
            if os.getenv("TTS_REQUIRE_FULL_PACKS") == "1":
                self.assertTrue(archive.is_file(), f"Missing language pack fixture: {archive.name}")
            if archive.is_file():
                offline.install(self.folder / "Models", pair, archive)
        for src, dst, text in (
            ("en", "zh-CN", "The train will arrive at nine tomorrow morning."),
            ("zh-CN", "en", "今天天气很好。"),
            ("ja", "zh-CN", "今日はいい天気です。"),
            ("ko", "zh-CN", "안녕하세요."),
        ):
            ready = all(offline.installed(self.folder / "Models", p) for p in offline.route(src, dst))
            if os.getenv("TTS_REQUIRE_FULL_PACKS") == "1":
                self.assertTrue(ready, f"Offline language route not installed: {src} to {dst}")
            if ready:
                answer = self.run_text(text, src, dst, local_only=True).text
                self.assertNotEqual(text, answer)
                self.assertNotIn("▁", answer)
                self.assertNotIn("<unk>", answer)
        self.assertTrue(offline.installed(self.folder / "Models", "en_zh"))
        self.send.assert_not_called()


class ImagePolicy(TestCase):
    def setUp(self):
        super().setUp()
        self.settings.save_profile(
            "volcengine",
            replace(Profile.default("volcengine"), identifier="test", endpoint="https://example.invalid"),
        )
        self.vault.save("volcengine", "sample")

    def submit(self):
        return submit_image(self.settings, self.vault, b"image", "zh-CN", self.send, self.token.check)

    def test_upload_requires_consent_and_valid_usage(self):
        with self.assertRaisesRegex(UserError, "授权"):
            self.submit()
        self.send.assert_not_called()
        self.settings.update(upload=True)
        self.send.return_value = {}
        with self.assertRaisesRegex(UserError, "用量"):
            self.submit()
        self.send.assert_called_once()
        self.assertNotIn("Image", self.send.call_args.kwargs["body"])
        self.assertEqual(image_count(self.folder, dt.date.today()), 0)

    def test_limit_and_failed_request_is_counted(self):
        self.settings.update(upload=True)
        self.send.side_effect = [{"Result": {"Points": [{"Value": 99}]}}, UserError("timeout")]
        with self.assertRaisesRegex(UserError, "timeout"):
            self.submit()
        self.assertEqual(image_count(self.folder, dt.date.today()), 100)
        self.assertEqual([call.args[0] for call in self.send.call_args_list], [VOLC + "/"] * 2)
        with self.assertRaisesRegex(UserError, "100"):
            self.submit()
        self.assertEqual(self.send.call_count, 2)
        self.assertEqual(image_count(self.folder, dt.date.today() + dt.timedelta(days=35)), 0)

    def test_server_limit_alone_stops_upload(self):
        self.settings.update(upload=True)
        self.send.return_value = {"Result": {"Points": [{"Value": 80}, {"Value": 20}]}}
        with self.assertRaisesRegex(UserError, "100"):
            self.submit()
        self.send.assert_called_once()

    def test_revocation_during_usage_request(self):
        self.settings.update(upload=True)

        def revoke(*args, **kwargs):
            self.settings.update(upload=False)
            return {"Result": {"Points": []}}

        self.send.side_effect = revoke
        with self.assertRaisesRegex(UserError, "取消"):
            self.submit()
        self.send.assert_called_once()
