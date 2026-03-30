# Remote File Access

Удалённый доступ к файлам Windows-компьютерьютера (просмотр и скачивание) без белого IP, через VPS-туннель. Работает в фоне, без окна/трея, с автозапуском и реконнектом.

## Схема работы

```
[Твой компьютер] ---интернет---> [VPS:8443] <---SSH туннель--- [Таргет компьютер]
  (клиент)                  (посредник)                    (server.ps1)
```

Таргет компьютер сам подключается к VPS и пробрасывает свой локальный порт.
Ты подключаешься к VPS и через туннель попадаешь на файловый сервер таргета.

## Файлы проекта

| Файл | Назначение |
|------|-----------|
| `config.json` | Настройки (VPS, порты, ключ авторизации, разрешённые пути) |
| `server.ps1` | Основной сервис: HTTP файл-сервер + SSH туннель + реконнект |
| `install.ps1` | Установщик: генерация ключей, создание Scheduled Task |
| `client.ps1` | Интерактивный клиент для удалённого доступа |
| `vps-setup.sh` | Скрипт настройки VPS |

---

## Пошаговая установка на примере

Допустим:
- **Таргет компьютер** — Windows 11, где нужен доступ к файлам
- **Твой компьютер** — откуда ты будешь подключаться (любая ОС)
- **VPS** — арендованный сервер с IP `185.100.50.25`, пользователь `root`

---

### Шаг 1 — VPS: арендовать и настроить

Купить любой дешёвый VPS (Hetzner, Timeweb, Aeza и т.д., от $3/мес). Нужен только Linux с SSH.

Подключиться к VPS по SSH и выполнить:

```bash
# Разрешить проброс портов наружу
echo "GatewayPorts yes" >> /etc/ssh/sshd_config
systemctl restart sshd

# Открыть порт 8443 в файрволе (если есть)
ufw allow 8443/tcp
```

Или скопировать `vps-setup.sh` на VPS и запустить:

```bash
bash vps-setup.sh 8443
```

---

### Шаг 2 — Таргет компьютер: скопировать проект и отредактировать конфиг

Скопировать всю папку проекта на таргет компьютер. Открыть `config.json` и вписать данные VPS:

```json
{
  "vps": {
    "host": "185.100.50.25",
    "port": 22,
    "user": "root",
    "ssh_key_path": "",
    "remote_port": 8443
  },
  "server": {
    "local_port": 7719,
    "auth_key": "",
    "allowed_roots": ["C:\\"],
    "denied_patterns": ["*.exe", "\\Windows\\", "\\Program Files\\", "\\$Recycle.Bin\\"],
    "max_file_size_mb": 500
  }
}
```

- `auth_key` — оставить пустым, установщик сгенерирует сам
- `allowed_roots` — какие диски/папки доступны (по умолчанию весь C:\)
- `denied_patterns` — что запрещено (системные папки, exe-файлы)

---

### Шаг 3 — Таргет компьютер: запустить установщик

Открыть PowerShell **от администратора** и выполнить:

```powershell
cd "C:\путь\к\папке\проекта"
powershell -ExecutionPolicy Bypass -File install.ps1
```

Установщик сделает следующее:

1. **Сгенерирует auth key** — выведет в консоль, например:
   ```
   [OK] Generated auth key: a7Bk9mNxPqR2sT4uVwYz1234567890abcdef
   ```
   **Запиши этот ключ!** Он нужен для подключения.

2. **Сгенерирует SSH ключ** и покажет команду для VPS:
   ```
   echo 'ssh-rsa AAAAB3... ' >> ~/.ssh/authorized_keys
   ```

3. **Создаст Scheduled Task** — сервис будет:
   - Запускаться при загрузке Windows
   - Работать скрыто (без окна, без трея)
   - Автоматически перезапускаться при сбое
   - Переподключать SSH туннель при обрыве

---

### Шаг 4 — VPS: добавить SSH ключ таргета

Установщик на шаге 3 показал публичный ключ. Подключиться к VPS и добавить его:

```bash
# На VPS:
echo 'ssh-rsa AAAAB3NzaC1yc2EAAAA... (ключ из вывода install.ps1)' >> ~/.ssh/authorized_keys
```

После этого таргет сможет подключаться к VPS без пароля.

---

### Шаг 5 — Твой компьютер: проверить доступ

Теперь с любого компьютерьютера в мире можно получить доступ к файлам таргета.

**Вариант A — интерактивный клиент (PowerShell):**

```powershell
.\client.ps1 -Server 185.100.50.25 -Key "a7Bk9mNxPqR2sT4uVwYz1234567890abcdef"
```

Пример сессии:
```
Connected! Server time: 2026-03-31T14:22:00
[/]> drives
  C:\ - Used: 234.5 GB, Free: 120.3 GB
  D:\ - Used: 500.0 GB, Free: 430.2 GB

[/]> ls C:\Users
  C:\Users (5 items)
  [DIR]  Administrator
  [DIR]  Public
  [DIR]  arkas
  [FILE] desktop.ini  (174 B)

[/]> cd C:\Users\arkas\Documents
[C:\Users\arkas\Documents]> ls
  [DIR]  Projects
  [FILE] notes.txt  (2.45 KB)
  [FILE] report.docx  (1.23 MB)

[C:\Users\arkas\Documents]> get report.docx
Downloading C:\Users\arkas\Documents\report.docx -> report.docx ...
Downloaded: report.docx (1.23 MB)

[C:\Users\arkas\Documents]> search password
  Found 2 results for 'password'
  [FILE] C:\Users\arkas\Documents\passwords.txt  (512 B)
  [DIR]  C:\Users\arkas\Documents\Projects\password-manager
```

**Вариант B — curl (Linux/Mac/Windows):**

```bash
KEY="a7Bk9mNxPqR2sT4uVwYz1234567890abcdef"

# Проверить что сервер доступен
curl -H "Authorization: Bearer $KEY" http://185.100.50.25:8443/api/ping

# Список дисков
curl -H "Authorization: Bearer $KEY" http://185.100.50.25:8443/api/drives

# Листинг папки
curl -H "Authorization: Bearer $KEY" "http://185.100.50.25:8443/api/list?path=C%3A%5CUsers"

# Скачать файл
curl -H "Authorization: Bearer $KEY" "http://185.100.50.25:8443/api/download?path=C%3A%5CUsers%5Carkas%5CDocuments%5Creport.docx" -o report.docx

# Поиск файлов
curl -H "Authorization: Bearer $KEY" "http://185.100.50.25:8443/api/search?path=C%3A%5CUsers&q=document"
```

---

## API endpoints

| Endpoint | Описание |
|----------|----------|
| `GET /api/ping` | Проверка доступности |
| `GET /api/drives` | Список дисков |
| `GET /api/list?path=C:\Users` | Содержимое директории |
| `GET /api/download?path=C:\file.txt` | Скачивание файла |
| `GET /api/info?path=C:\file.txt` | Информация о файле/папке |
| `GET /api/search?path=C:\Users&q=doc` | Поиск файлов по имени |

Все запросы требуют заголовок: `Authorization: Bearer <auth_key>`

---

## Управление сервисом (на таргет компьютере)

```powershell
# Остановить сервис
Stop-ScheduledTask -TaskName "RemoteFileAccess"

# Запустить сервис
Start-ScheduledTask -TaskName "RemoteFileAccess"

# Полное удаление
powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall

# Посмотреть логи
Get-Content service.log -Tail 50

# Проверить статус
Get-ScheduledTask -TaskName "RemoteFileAccess" | Select-Object State
```

---

## Безопасность

- Все запросы требуют `Authorization: Bearer <key>` — без ключа получаешь 401
- SSH-подключение к VPS только по ключу (не по паролю)
- HTTP-сервер слушает **только** `127.0.0.1` — без туннеля к нему нельзя подключиться
- Можно ограничить доступные диски/папки через `allowed_roots` в конфиге
- Можно заблокировать паттерны файлов через `denied_patterns`
- Лимит на размер скачиваемого файла (`max_file_size_mb`, по умолчанию 500 МБ)
