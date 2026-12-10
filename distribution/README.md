# Подготовка Aura Glass для источника

Версия: **0.1.0**. Проверено: **iPhone X (iPhone10,6, arm64), iOS 16.7.5**.
arm64e собран, но на устройстве не проверен.

В `aura-glass/`: `icon.png` (256×256), `index.html` (HTML-карточка для Zebra),
`sileo.json` (нативная карточка Sileo).

Для публикации разместить папку на публичном HTTPS-хостинге и добавить в
индекс `Packages` будущего APT-репозитория абсолютные URL:

```text
Icon: https://YOUR-REPO/depictions/aura-glass/icon.png
Depiction: https://YOUR-REPO/depictions/aura-glass/
SileoDepiction: https://YOUR-REPO/depictions/aura-glass/sileo.json
```

Это шаблон: заменить YOUR-REPO реальным адресом перед публикацией. Не добавлять
фиктивные URL в control. В APT-источнике также нужны .deb, индекс Packages
(и сжатые варианты), Release и настройки подписи выбранного хостинга.
Приватные raw GitHub URL для публичных карточек не подходят.

Идентификатор пакета и домен настроек: `io.github.ratnik00.auraglass`.
При установке старый пакет заменяется; его настройки переносятся без
перезаписи существующих настроек Aura Glass.

Формат Sileo: https://developer.getsileo.app/native-depictions
