<div align="center">

<img src="assets/banner.svg" alt="Paqet-Panel" width="100%" />

<h3>پنل وب حرفه‌ای برای مدیریت تونل‌های چند‌هسته‌ای روی چند سرور · Professional Web Panel for Multi-Core Tunnels on Multiple Servers</h3>

[![Release](https://img.shields.io/badge/release-v0.10.46-2ea44f?style=flat-square)](https://github.com/behzadea12/Paqet-Panel/releases/tag/v0.10.46)
[![Platforms](https://img.shields.io/badge/linux-amd64%20%7C%20arm64%20%7C%20armv7%20%7C%20386%20%7C%20riscv64-0969da?style=flat-square)](#fa-requirements)
[![Cores](https://img.shields.io/badge/tunnel%20cores-9-8250df?style=flat-square)](#fa-features)
[![Languages](https://img.shields.io/badge/UI%20languages-8%20(RTL%20ready)-bf3989?style=flat-square)](#fa-features)
[![Go](https://img.shields.io/badge/Go-1.27.5-00ADD8?style=flat-square&logo=go&logoColor=white)](https://go.dev/)
[![License](https://img.shields.io/badge/license-proprietary-6e7781?style=flat-square)](LICENSE)

**[فارسی](#fa)** &nbsp;·&nbsp; **[English](#en)**

</div>

---

<a id="fa"></a>

<div dir="rtl" align="right">

## 🇮🇷 فارسی

**Paqet-Panel** یه پنل وب سبک، سریع و حرفه‌ای برای ساخت و مدیریت تونل‌های شبکه‌ست؛ از تک‌سرور گرفته تا چندین سرور و نود با **۹ هستهٔ تونل مختلف** زیر یه سقف. پشت‌صحنه همه‌چیز جدی و مهندسی‌شده‌ست (mTLS بین پنل و نودها، فایروال خودکار با رول‌بک، بررسی چک‌سام و سلامت سرویس)، ولی تو رابط کاربری همه‌چیز طوری چیده شده که ساخت، تست و نگهداری تونل‌ها ساده و بی‌دردسر باشه.

> این مخزن فقط برای توزیع **باینری‌های آماده و اسکریپت‌های نصب و مدیریت** هست.

**فهرست بخش‌ها:**

**مستندات کامل:** [مستندات فارسی](https://behzadea12.github.io/paqet-docs/fa/) · [فهرست فلگ‌های نصب](https://behzadea12.github.io/paqet-docs/fa/install/flags) · [آپدیت و برگشت](https://behzadea12.github.io/paqet-docs/fa/install/update)
[نصب سریع](#fa-install) · [امکانات اصلی](#fa-features) · [افزودن و آپدیت نود](#fa-nodes) · [آپدیت، بکاپ و رول‌بک](#fa-updating) · [حذف](#fa-uninstall) · [پیش‌نیازها و فایل‌های ریلیز](#fa-requirements) · [تازه‌های اخیر](#fa-recent) · [امنیت](#fa-security) · [ارتباط و پشتیبانی](#fa-support)

<a id="fa-install"></a>

### 🚀 نصب سریع

روی یه سرور لینوکس با `systemd` و دسترسی `root`، این یه خط رو اجرا کن:

</div>

```bash
curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash
```

<div dir="rtl" align="right">

این دستور **نصاب تعاملی** رو باز می‌کنه (زبان‌های منو: `en`، `zh`، `ru` با `--lang`) و مرحله‌به‌مرحله برای نصب یا آپدیت **پنل** یا **نود**، تنظیم دامنه و HTTPS (با Let's Encrypt یا گواهی موجود)، مدیریت بکاپ و رول‌بک، بررسی سلامت سرویس و تغییر پورت راهنماییت می‌کنه. بعد از نصب، هر وقت توی ترمینال بزنی `paqet-panel`، دوباره همون منوی مدیریت باز می‌شه.

اگه می‌خوای **غیرتعاملی** (با فلگ و `--yes`) نصب کنی:

</div>

```bash
# نصب پنل (پیش‌فرض روی 127.0.0.1:8480؛ با --port یا --domain قابل تنظیمه)
curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash -s -- panel --yes

# نصب پنل با دامنه و HTTPS خودکار (Let's Encrypt روی پورت 443)
curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash -s -- panel --domain panel.example.com --email you@example.com --yes

# نصب نود روی سرور دوم (با توکن گرفته‌شده از پنل)
curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash -s -- node --token JOIN_TOKEN --yes

# نصب آفلاین از پوشه یا آرشیو محلی ریلیز
sudo bash install.sh panel --from /path/to/release-dir --yes
```

<div dir="rtl" align="right">

> **نکتهٔ مهم:** پسورد پیش‌فرض وجود نداره. بعد از نصب پنل، اولین ادمین رو با این دستور بساز (و اگه پنل روی `127.0.0.1:8480` نصب شده، با تانل SSH بهش وصل شو):

</div>

```bash
sudo -u "$(stat -c %U /var/lib/paqet-panel)" /opt/paqet-panel/bin/paqet-panel admin create \
  -config /etc/paqet-panel/panel.yaml --username admin
```

<div dir="rtl" align="right">

<a id="fa-features"></a>

### ✨ امکانات اصلی

#### 🧠 ۹ هستهٔ تونل در یک پنل
- **پکت (Paqet):** پشتیبانی کامل از فرمت‌های کانفیگ `v1` و `v2` تا هستهٔ `v4.68.0`؛ شامل `httppoll`، `bond_scheduler` (`stream` / `stripe`)، `kcp_queue_limit`، `hysteria2.udp_buf`، `sni_list` / `sni_rotate`، `syslog_mimic`، کنترل ازدحام `brutal` و تنظیم آدرس مبدأ و بازگشت (`source_ip` / `return_ip`) روی هسته‌های نسخهٔ ۴ به بالا.
  - **ترنسپورت جدید `esp` (IPsec ESP خام، پروتکل IP شمارهٔ ۵۰):** برای هستهٔ پکت `v4.68.0` و بالاتر فعاله. می‌تونی مستقل ازش استفاده کنی، به‌عنوان پایهٔ carrier بذاریش (`base: esp` همراه با `security: noise` و `framing: raw`) یا توی گروه‌های `bond` و `auto` به کار ببریش. هم حالت مستقیم (direct) رو پشتیبانی می‌کنه هم معکوس (reverse). پنل شناسه‌های SPI رو خودش انتخاب می‌کنه و جلوی هم‌پوشانی‌شون بین تونل‌های ESP روی یه نود رو می‌گیره. توی ویزارد جفتی و تستر پروتکل هم هست و کل گزینه‌هاش به هر ۸ زبان پنل ترجمه شده.
- **GOST v2 و GOST v3:** قالب‌های رله با ترنسپورت‌های `tcp`، `mtcp`، `h2c`، `h3`، `ohttp`، `otls`، `pht` / `phts`، `ssh` و `obfs4` (در نسخهٔ v2 با ساخت خودکار کلید و هویت سرور).
- **۶ هستهٔ دیگر:** **WaterWall**، **rathole**، **BackPack**، **Rakhsh** (با صفحهٔ اختصاصی **مجموعهٔ Rakhsh** و ساخت خودکار تونل روی چند نود)، **WatTunnel** و **C-Tunnel**.

#### 🧭 ویزارد جفتی و تستر پروتکل
- **تستر پروتکل برای هر ۹ هسته:** دکمهٔ **«ارسال به ویزارد»** روی هر نتیجهٔ موفق — سرورها، هسته، قالب و پورت‌های سازگار با CDN رو خودش برات انتخاب می‌کنه.
- **ویزارد ساخت تونل تکی و جفتی:** انتخاب خودکار پورت آزاد، تشخیص شبکه، هشدار تداخل پورت، ویرایش زندهٔ هر دو کادر YAML در مرحلهٔ Review (حتی روی موبایل) و به‌روزرسانی خودکار آدرس‌های YAML موقع عوض کردن سرور مبدأ یا مقصد.
- **قالب‌های ESP:** تونل `esp` رو مستقیم یا معکوس توی ویزارد جفتی بساز و قبلش با تستر پروتکل امتحانش کن.

#### 🌐 مدیریت چندنودی، عملیات و UX
- **نام دلخواه برای سرور پنل:** یه اسم مشخص برای میزبان پنل بذار تا کنارش نشان **Panel** بیاد و تو لیست‌ها و دراپ‌داون‌ها راحت تشخیصش بدی.
- **تغییر پورت پنل از داخل UI:** از بخش تنظیمات پورت پنل رو عوض کن؛ خودش بکاپ می‌گیره، سرویس رو ری‌استارت می‌کنه، سلامت رو چک می‌کنه و اگه مشکلی پیش بیاد برمی‌گردونه سر جاش.
- **فایروال خودکار، پروکسی معکوس و مانیتورینگ:** مدیریت قواعد `iptables` با پیش‌نمایش و رول‌بک، ریورس پروکسی آماده با `paqet-caddy` (نسخهٔ `v2.11.7`)، نمودار ترافیک، آپتایم، سهمیه، اعلان تلگرام و صفحهٔ وضعیت عمومی.
- **سریع و ۸‌زبانه:** با Code-Splitting فرانت‌اند، حجم فایل اصلی JavaScript برنامه از حدود **۲.۹ مگابایت** به حدود **۹۱ کیلوبایت** رسیده؛ کتابخانه‌ها و ترجمه‌ها در فایل‌های جداگانه بارگذاری می‌شن. رابط کاربری از **۸ زبان** (انگلیسی، فارسی راست‌به‌چپ، عربی راست‌به‌چپ، روسی، ترکی، اسپانیایی، ویتنامی و چینی) پشتیبانی می‌کنه.

<p align="center">
  <img src="assets/diagram-fa.svg" alt="معماری Paqet-Panel و نودها" width="100%" />
</p>

<a id="fa-nodes"></a>

### 🔗 افزودن و آپدیت نودها

1. توی پنل برو به **نودها ← افزودن نود (Nodes → Add node)** و یه توکن یک‌بارمصرف بساز (یا از نصب خودکار با SSH همراه با بررسی Host Key استفاده کن).
2. دستور نصب نود رو روی سرور مقصد اجرا کن تا با **mTLS** به پنل وصل بشه.
3. برای هر نود می‌تونی نسخهٔ هسته‌ها رو جداگانه نصب یا عوض کنی (یا باینری دلخواه رو توی `/opt/paqet/cores/<core>/<version>/` بذاری).

**آپدیت نودها بدون نیاز به دسترسی گیت‌هاب (`node-dist`):**
پنل می‌تونه آپدیت نود رو مستقیم از بستهٔ محلی خودش (`/opt/paqet-panel/node-dist`) برای نودهای متصل بفرسته — **حتی اگه معماری CPU نود با پنل فرق داشته باشه** و نود به گیت‌هاب دسترسی نداشته باشه.
> **نکته:** نودهایی که نسخه‌شون قدیمی‌تر از `v0.10.33` هست و معماری‌شون با پنل فرق داره، یه بار باید دستی آپدیت بشن؛ از اون به بعد مستقیم از طریق پنل آپدیت می‌شن.

<a id="fa-updating"></a>

### 🔄 آپدیت، بکاپ و رول‌بک

آپدیت پنل و نود **هیچ تونل در حال اجرایی رو ری‌استارت نمی‌کنه** و نیاز به مایگریشن دستی دیتابیس نداره.

- **روش پیشنهادی (منوی تعاملی):** دستور `paqet-panel` رو بزن و گزینهٔ **Panel → Upgrade or downgrade panel** (یا برای نود **Node → Upgrade or downgrade node**) رو انتخاب کن. منو قبل از آپدیت در `/var/backups/paqet-installer` بکاپ می‌گیره، بعد از آپدیت سلامت `/healthz` رو بررسی می‌کنه و در صورت خطا خودش برمی‌گردونه. هر وقت هم بخوای می‌تونی از همون منو با **Backup and restore → Restore from backup** به نصب قبلی برگردی.
- **آپدیت غیرتعاملی (CLI):** اجرای مستقیم `install.sh panel --yes` (یا `node --yes`) چک‌سام `SHA256SUMS` رو بررسی می‌کنه و اگه پنل یا نود از قبل نصب باشه، **قبل از آپدیت خودکار بکاپ می‌گیره**.
- **محل و تعداد بکاپ‌ها:** هم منوی تعاملی و هم آپدیت مستقیم با `install.sh` بکاپ رو در `/var/backups/paqet-installer` ذخیره می‌کنن و فقط **۵ بکاپ آخر** رو (به تفکیک نقش `panel` و `node`) نگه می‌دارن؛ بکاپ‌های قدیمی‌تر پاک می‌شن. اگه ساخت بکاپ در آپدیت مستقیم ناموفق باشه، نصاب هشدار می‌ده و ادامه می‌ده. نصب تازه بکاپ نمی‌سازه.
- **محافظت از خودآپدیت‌ها:** `update-guard.sh` روی خودآپدیت‌ها نظارت داره؛ اگه نسخهٔ جدید ۳ بار بالا بیاد و سالم بودنش تأیید نشه، در شروع بعدی خودکار باینری قبلی رو برمی‌گردونه.

<a id="fa-uninstall"></a>

### 🧹 حذف (Uninstall)

از داخل منوی `paqet-panel` گزینهٔ **Panel → Uninstall panel** (یا برای نود **Node → Uninstall node**) رو بزن، یا مستقیم با `install.sh` اجرا کن:

</div>

```bash
# حذف سرویس پنل یا نود (پیش‌فرض: کانفیگ‌ها، دیتابیس و تونل‌ها دست‌نخورده می‌مونن)
curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash -s -- uninstall panel

# فلگ‌های اختیاری: --purge (حذف دیتا، کانفیگ و کاربر سرویس) و --remove-tunnels (حذف تونل‌های ساخته‌شده توسط پنل، هسته‌ها و قواعد فایروال خودکارشون)
```

<div dir="rtl" align="right">

<a id="fa-requirements"></a>

### 📋 پیش‌نیازها و فایل‌های ریلیز

- **سیستم‌عامل:** لینوکس با `systemd` (Debian، Ubuntu، Rocky/Alma، Arch و ...)
- **معماری‌های پشتیبانی‌شده:** `linux/amd64`، `linux/arm64`، `linux/armv7`، `linux/386`، `linux/riscv64`
- **ابزارهای پایه:** `curl`، `tar`، `xz`، `sha256sum`، `install` (از coreutils) و `cmp`. نصاب می‌تونه ابزارهای نصب‌نشده رو خودش نصب کنه. `openssl` (نسخهٔ 3.x) اختیاریه و فقط وقتی لازمه که با `--pubkey` امضای ریلیز رو بررسی کنی.
- **محتویات هر آرشیو (`paqet-release-v0.10.46-linux-<arch>.tar.xz`):** `paqet-panel-linux-<arch>`، `paqet-node-linux-<arch>`، `paqet-caddy-linux-<arch>` (نسخهٔ Caddy `v2.11.7`)، `install.sh`، `uninstall.sh`، `update-guard.sh` و فایل `SHA256SUMS` داخلی.

<a id="fa-recent"></a>

### 🆕 تازه‌های v0.10.43 تا v0.10.46

- **بررسی چک‌سام دلخواه:** اگه با `--sha256` یه چک‌سام مشخص بدی، نصاب حتماً فایل رو با همون مقایسه می‌کنه، حتی اگه `SHA256SUMS` هم کنار فایل باشه.
- **نصب آفلاین ساده‌تر:** `--from DIR` حالا آرشیو `.tar.xz` ریلیز رو که داخل اون پوشه گذاشتی خودش پیدا می‌کنه، بررسی می‌کنه و نصب می‌کنه.
- **دریافت جداگانهٔ هسته:** تنظیمات مخصوص دانلود پنل دیگه روی دریافت هسته از مخزن `--core-repo` اثر نمی‌ذاره.
- **بکاپ خودکار در آپدیت خط فرمان:** آپدیت مستقیم با `install.sh` (از جمله با `--yes`) قبل از تغییر، از نصب فعلی بکاپ می‌گیره و مثل منو ۵ بکاپ آخر هر نقش رو نگه می‌داره.
- **آزمایش دقیق‌تر کانفیگ:** وقتی برای تونل جدید GOST v3، GOST v2 یا WaterWall نسخهٔ مشخصی از هسته انتخاب کنی، کانفیگ قبل از ساخت با همون نسخه آزمایش می‌شه.
- **حفظ شناسهٔ SPI:** اگه شناسهٔ SPI رو به صورت هگزادسیمال (مثلاً `0x10100100`) نوشته باشی، ذخیره از طریق فرم همون شکل نوشتن رو حفظ می‌کنه.
- **بهبود رابط فارسی و عربی:** نام ترکیبی سرور پنل در فهرست‌های انتخاب درست نمایش داده می‌شه و دکمه‌های کپی و دانلود دیگه روی خط اول کادر YAML قرار نمی‌گیرن.
- **باز شدن خیلی سریع‌تر صفحهٔ تونل‌ها:** تونل‌هایی که کانفیگشون در دایرکتوری‌های اضافه قرار داره، روی سرورهای شلوغ هم خیلی سریع‌تر باز می‌شن.
- **حفاظت بیشتر از لینک صفحهٔ وضعیت:** اگه موقع پاسخ‌گویی به یه درخواست خطای داخلی پیش بیاد، لینک مخفی صفحهٔ وضعیت عمومی دیگه در لاگ خطا ثبت نمی‌شه.
- **راهنماها و لینک‌های دقیق‌تر:** متن راهنمای ارسال بکاپ به تلگرام در هر ۸ زبان اصلاح شد تا شرط واقعی (رمزنگاری بکاپ‌های زمان‌بندی‌شده) را بگوید، ارجاع‌های داخلی به سایت مستندات عمومی لینک شدند، نام‌گذاری فارسی بخش Rakhsh با مستندات یکسان شد و راهنمای خط فرمان `install.sh` و `paqet-panel` / `paqet-node` به‌روز شد.

<a id="fa-security"></a>

### 🔐 امنیت

- ارتباط پنل و نودها به صورت پیش‌فرض روی **mTLS** با گواهی اختصاصی هر نود انجام می‌شه؛ حالت اختیاری TLS همراه با کلید API هم وجود داره.
- همهٔ آرشیوها و اسکریپت‌ها قبل از نصب با `SHA256SUMS` چک می‌شن.
- سطح دسترسی نقش‌محور (**RBAC**) با ادمین‌های محدودشده، ورود دومرحله‌ای (**2FA / TOTP**) و کلید امنیتی **WebAuthn**، لینک دعوت قابل‌لغو، تایید مجدد پسورد برای Restore و Rollback، و مسدودسازی هوک‌های اجرایی GOST v3 و اسکریپت‌های TUN در WaterWall.
- کلیدهای تونل، از جمله کلیدهای ESP، همون‌طور که در کانفیگ نوشته شدن در پنل و API به کاربرهایی که به اون تونل دسترسی دارن نمایش داده می‌شن.
- پسورد حساب‌های پنل فقط به صورت هش‌شده با **Argon2id** ذخیره می‌شه و برگردونده نمی‌شه. توکن ربات تلگرام با AES-256-GCM رمزنگاری و ذخیره می‌شه و API اون رو برنمی‌گردونه.
- بکاپ‌های پنل رو می‌تونی با یه رمز عبور رمزنگاری کنی (**scrypt + AES-256-GCM**). لینک مخفی صفحهٔ وضعیت عمومی هم در لاگ‌ها ثبت نمی‌شه.

<a id="fa-support"></a>

### 📬 ارتباط و پشتیبانی

- کانال تلگرام (خبرها و آپدیت‌ها): [t.me/BehzadEa12](https://t.me/BehzadEa12)
- پشتیبانی و ارتباط مستقیم: [t.me/Behzad_Developer](https://t.me/Behzad_Developer)
- لایسنس و حقوق شخص ثالث: فایل‌های [LICENSE](LICENSE) و [NOTICE](NOTICE) رو ببین.

</div>

---

<a id="en"></a>

## 🇬🇧 English

**Paqet-Panel** is a fast, lightweight web panel for deploying and managing multi-core tunnels across multiple Linux servers — bringing **9 tunnel cores** into one clean, unified interface. Under the hood it handles the hard operational work (mTLS between panel and nodes, safe firewall rollbacks, checksum verification, health-checked updates), while keeping daily tunnel setup and management straightforward.

> This repository distributes **pre-built binaries and installer/management scripts only**.

**Contents:**

**Full documentation:** [English docs](https://behzadea12.github.io/paqet-docs/en/) · [Installer flags](https://behzadea12.github.io/paqet-docs/en/install/flags) · [Updating and rollback](https://behzadea12.github.io/paqet-docs/en/install/update)
[Quick start](#en-install) · [Features](#en-features) · [Node setup & updates](#en-nodes) · [Updating, backups & rollback](#en-updating) · [Uninstalling](#en-uninstall) · [Requirements & release assets](#en-requirements) · [Recent changes](#en-recent) · [Security](#en-security) · [Support & license](#en-support)

<a id="en-install"></a>

### 🚀 Quick start

On a Linux server with `systemd`, as `root`, run the interactive installer:

```bash
curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash
```

The installer opens an interactive setup and management menu (`en`, `zh`, `ru` via `--lang`) for installing or upgrading the **panel** or a **node**, configuring HTTPS (Let's Encrypt or existing certificates), managing backups and rollbacks, checking service health, and changing listen ports. After installation, run `paqet-panel` anytime from the shell to reopen the management menu.

Non-interactive installs are also supported:

```bash
# Install panel (defaults to 127.0.0.1:8480; pass --port or --domain to expose)
curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash -s -- panel --yes

# Install panel with domain and automatic HTTPS (Let's Encrypt on port 443)
curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash -s -- panel --domain panel.example.com --email you@example.com --yes

# Install remote node (using the join token generated in the panel)
curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash -s -- node --token JOIN_TOKEN --yes

# Offline install from a local release directory or archive
sudo bash install.sh panel --from /path/to/release-dir --yes
```

> [!IMPORTANT]
> There is no default password. After installing the panel, create the first administrator account (and open an SSH tunnel if listening on loopback `127.0.0.1:8480`):

```bash
sudo -u "$(stat -c %U /var/lib/paqet-panel)" /opt/paqet-panel/bin/paqet-panel admin create \
  -config /etc/paqet-panel/panel.yaml --username admin
```

<a id="en-features"></a>

### ✨ Features

#### 🧠 9 Tunnel Cores in One Panel
- **Paqet:** full `v1` and `v2` config support verified up to core `v4.68.0`, including `httppoll`, `bond_scheduler` (`stream` / `stripe`), `kcp_queue_limit`, `hysteria2.udp_buf`, `sni_list` / `sni_rotate`, `syslog_mimic`, `brutal` congestion control, and custom packet source/return IP (`source_ip` / `return_ip`) configuration on v4+ cores.
  - **New `esp` transport (raw IPsec ESP, IP protocol 50):** requires paqet core `v4.68.0` or later. Available as a standalone transport, as a carrier base (`base: esp` with `security: noise` and `framing: raw`), and in `bond` and `auto` groups, in both direct and reverse modes. The panel automatically selects SPI values and detects overlaps between ESP tunnels on the same node. Available in the paired wizard and protocol tester, with all new options translated into all 8 UI languages.
- **GOST v2 & GOST v3:** relay templates covering `tcp`, `mtcp`, `h2c`, `h3`, `ohttp`, `otls`, `pht` / `phts`, `ssh`, and `obfs4` (v2, with automatic server identity generation).
- **6 Additional Cores:** **WaterWall**, **rathole**, **BackPack**, **Rakhsh** (with a dedicated **Rakhsh Fleet** overview and multi-node generator), **WatTunnel**, and **C-Tunnel**.

#### 🧭 Guided Pair Wizard & Protocol Tester
- **Protocol Tester across all 9 cores:** one-click **"Send to wizard"** on any passing result row, automatically pre-selecting servers, core, template, and CDN-compatible ports.
- **Single-side & paired tunnel wizard:** automatic free-port selection, network detection, port-clash warnings, live editable YAML boxes for both sides in the review step (including on mobile), and automatic YAML address refresh when changing the source or destination server dropdowns.
- **ESP templates:** create direct or reverse `esp` tunnels in the paired wizard and test them with the protocol tester.

#### 🌐 Multi-Server Operations, Performance & UX
- **Custom panel host display name:** assign a custom label to the panel server, displayed with a compact **Panel** badge across views and dropdowns.
- **In-UI panel port changes:** change the panel listen port from Settings with automatic config backup, health verification, and rollback on failure.
- **Operations toolkit:** automatic `iptables` firewall management with preview and rollback, bundled reverse proxy (`paqet-caddy` `v2.11.7` with `caddy-l4` and Cloudflare DNS), traffic charts, uptime tracking, quotas, Telegram alerts, and a public status page.
- **Fast & multilingual:** route- and locale-level code-splitting shrinks the main application JavaScript file from ~**2.9 MB** to ~**91 kB** (libraries and translations load as separate files), across **8 UI languages** (English, Persian RTL, Arabic RTL, Russian, Turkish, Spanish, Vietnamese, Chinese).

<p align="center">
  <img src="assets/diagram-en.svg" alt="Paqet-Panel architecture diagram" width="100%" />
</p>

<a id="en-nodes"></a>

### 🔗 Node Setup & Local Cross-Arch Updates

1. In the panel, open **Nodes → Add node** to generate a one-time join token (or use SSH auto-add with host-key verification).
2. Run the node install command on the remote Linux server to enroll over **mTLS**.
3. Manage core versions independently per node, or drop custom core binaries into `/opt/paqet/cores/<core>/<version>/`.

**Push node updates without GitHub access (`node-dist`):**
The panel can push updates directly from its local bundle (`/opt/paqet-panel/node-dist`) to enrolled nodes — **even across different CPU architectures** — without requiring GitHub access on remote nodes.
> **Note:** Nodes running a version older than `v0.10.33` on a different CPU architecture than the panel require a one-time manual update first; subsequent updates can be pushed directly from the panel.

<a id="en-updating"></a>

### 🔄 Updating, Backups & Rollback

Upgrades require **no manual database migration** and **never restart running tunnels** or their core processes.

- **Recommended (interactive menu):** run `paqet-panel` and choose **Panel → Upgrade or downgrade panel** (or **Node → Upgrade or downgrade node**). The menu backs up to `/var/backups/paqet-installer` before upgrading, checks `/healthz` afterwards, and rolls back automatically on failure. You can also restore a previous installation at any time from **Backup and restore → Restore from backup** in the same menu.
- **Non-interactive CLI upgrade:** running `install.sh panel --yes` (or `node --yes`) verifies `SHA256SUMS` and, when the panel or node is already installed, **automatically creates a backup before upgrading**.
- **Backup location and retention:** both the interactive menu and direct `install.sh` upgrades save backups in `/var/backups/paqet-installer` and keep only the **last 5 backups per role** (`panel` / `node`); older ones are deleted. If the backup fails during a direct upgrade, the installer prints a warning and continues. A fresh install does not create a backup.
- **Self-update protection:** `update-guard.sh` watches self-updates; after 3 starts of the new version without confirmation that it is healthy, the next start automatically restores the previous binary.

<a id="en-uninstall"></a>

### 🧹 Uninstalling

Run `paqet-panel` and choose **Panel → Uninstall panel** (or **Node → Uninstall node**), or run:

```bash
# Removes the panel or node service (by default configs, data, and running tunnels are kept)
curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash -s -- uninstall panel

# Optional flags: --purge (remove data, config, and the service user) and --remove-tunnels (remove panel-managed tunnels, the cores, and their automatic firewall rules)
```

<a id="en-requirements"></a>

### 📋 Requirements & Release Assets

- **OS:** Linux with `systemd` (Debian, Ubuntu, Rocky/Alma, Arch, etc.)
- **Architectures:** `linux/amd64`, `linux/arm64`, `linux/armv7`, `linux/386`, `linux/riscv64`
- **Tools:** `curl`, `tar`, `xz`, `sha256sum`, `install` (from coreutils), and `cmp`. The installer can install missing tools for you. `openssl` (3.x) is optional and only required when verifying release signatures with `--pubkey`.
- **Each release archive (`paqet-release-v0.10.46-linux-<arch>.tar.xz`) contains:** `paqet-panel-linux-<arch>`, `paqet-node-linux-<arch>`, `paqet-caddy-linux-<arch>` (Caddy `v2.11.7`), `install.sh`, `uninstall.sh`, `update-guard.sh`, and an inner `SHA256SUMS`.

<a id="en-recent"></a>

### 🆕 Recent changes (v0.10.43 – v0.10.46)

- **Explicit checksum pinning:** if you pass a checksum with `--sha256`, the installer always verifies the file against it, even when a `SHA256SUMS` file sits next to the download.
- **Easier offline installs:** `--from DIR` now finds, verifies, and installs a release `.tar.xz` archive stored in that directory.
- **Separate core downloads:** options used to download the panel no longer affect fetching the core from the repository given by `--core-repo`.
- **Automatic backups on command-line upgrades:** upgrading directly with `install.sh` (including with `--yes`) backs up the current installation first and keeps the last 5 backups per role, just like the menu.
- **More accurate config tests:** when you choose a specific core version for a new GOST v3, GOST v2, or WaterWall tunnel, the config is tested with that version before the tunnel is created.
- **SPI values kept as written:** saving through the form keeps hexadecimal SPI values (for example `0x10100100`) in hexadecimal.
- **Persian and Arabic interface polish:** mixed-language panel server names display correctly in dropdowns, and the copy and download buttons no longer cover the first line of the YAML box.
- **Much faster tunnel pages:** tunnels whose configs live in extra config directories now open much faster, even on busy servers.
- **Safer error logs:** if an internal error occurs while handling a request, the secret link of the public status page is no longer written to the error log.
- **Clearer UI hints, docs links & CLI help:** updated the Telegram backup hint in all 8 languages to reflect the real encryption requirement, replaced internal doc-file mentions with links to the public documentation site, aligned Persian Rakhsh wording with the docs, and updated `install.sh`, `paqet-panel`, and `paqet-node` help texts.

<a id="en-security"></a>

### 🔐 Security

- Panel-to-node communication uses **mutual TLS (mTLS)** by default, with per-node certificates issued during enrollment; TLS with an API key is also available as an optional mode.
- Release archives and scripts are verified against `SHA256SUMS` before installation.
- **RBAC** with scoped admins, **2FA (TOTP)** and **WebAuthn** security keys, revocable invite links, password re-confirmation on restore and rollback, and strict config validation blocking GOST v3 command hooks and WaterWall TUN scripts.
- Tunnel keys, including ESP keys, are shown as written in the configuration, in both the panel and the API, to users who have access to those tunnels.
- Panel account passwords are stored only as **Argon2id** hashes and are never returned. The Telegram bot token is stored encrypted with AES-256-GCM and is not returned by the API.
- Panel backups can be encrypted with a passphrase (**scrypt + AES-256-GCM**). The secret link of the public status page is left out of the logs.

<a id="en-support"></a>

### 📬 Support & License

- Telegram Channel (updates): [t.me/BehzadEa12](https://t.me/BehzadEa12)
- Support & Contact: [t.me/Behzad_Developer](https://t.me/Behzad_Developer)
- License & third-party notices: see [LICENSE](LICENSE) and [NOTICE](NOTICE).
