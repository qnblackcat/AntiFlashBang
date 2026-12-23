# AntiFlashBang

Prevents the apps you choose from **raising the screen brightness** (QR codes, payment codes, membership cards, tickets...).

- Pick the apps in **AntiFlashBang → Blocked apps**. None are blocked by default.
- Only sudden jumps are blocked, so small, smooth changes still pass.
- Optional: apps may raise the brightness when the screen is already bright (above 80%, adjustable), e.g. outdoors.
- Experimental Tilt to Brighten: after a block, turn the phone towards the scanner (away from your face) and the brightness goes up; turn it back and it dims again. 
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
