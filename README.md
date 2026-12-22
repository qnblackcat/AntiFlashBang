# AntiFlashBang

Prevents the apps you choose from **raising the screen brightness** (QR codes, payment codes, membership cards, tickets...).

- Pick the apps in **AntiFlashBang → Blocked apps**. None are blocked by default.
- Only sudden jumps are blocked, so smooth changes such as brightness swipes in video players still work. The threshold is adjustable (default: more than 15% of the slider).
- Control Center, the hardware buttons and auto-brightness are not affected.
- Requires iOS 14 or later.

## Build

<details>
<summary>Build instructions</summary>

Build with Theos (roothide fork).

```sh
make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless
make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide
```

</details>

## License

AntiFlashBang is licensed under the MIT License. See [LICENSE](LICENSE).

© 2026 Qn (Đạt Nguyễn)
