# Инструкции по развертыванию PaddleOCR-VL PDF Table Extraction

## Обзор архитектуры

Проект использует микросервисную архитектуру с следующими компонентами:

- **PDF Processing Service** - конвертация PDF в изображения
- **OCR Service** - обработка изображений с PaddleOCR-VL
- **Table Extraction Service** - извлечение и структурирование таблиц
- **Excel Export Service** - сохранение таблиц в XLSX
- **API Gateway** - маршрутизация запросов
- **Database Service** - PostgreSQL для хранения данных
- **Monitoring Service** - Prometheus + Grafana для мониторинга

## Предварительные требования

### Системные требования
- **OS**: Ubuntu 20.04+ или Debian 11+
- **RAM**: Минимум 8GB (рекомендуется 16GB+)
- **CPU**: Минимум 4 ядра (рекомендуется 8+)
- **GPU**: NVIDIA GPU с CUDA поддержкой (опционально, но рекомендуется)
- **Диск**: Минимум 50GB свободного места

### Программное обеспечение
- Docker 20.10+
- Docker Compose 2.0+
- Git
- SSH сервер

## Пошаговое развертывание

### 1. Подготовка ProxMox сервера

```bash
# Подключение к серверу
ssh root@192.168.0.100

# Запуск скрипта настройки
chmod +x /path/to/setup-proxmox.sh
./setup-proxmox.sh
```

### 2. Настройка SSH ключей

На локальной машине:
```bash
# Генерация SSH ключей
ssh-keygen -t rsa -b 4096 -f ~/.ssh/paddleocr_deploy_key -N ""

# Копирование публичного ключа на сервер
ssh-copy-id -i ~/.ssh/paddleocr_deploy_key.pub deploy@192.168.0.100
```

### 3. Клонирование репозитория

На сервере:
```bash
# Переход в директорию проекта
cd /opt/paddleocr-vl-pdf-extractor

# Клонирование репозитория
git clone <your-repository-url> .

# Установка прав доступа
chown -R deploy:deploy /opt/paddleocr-vl-pdf-extractor
```

### 4. Настройка GitHub Secrets

В настройках GitHub репозитория добавьте следующие секреты:

- `SSH_PRIVATE_KEY`: содержимое файла `~/.ssh/paddleocr_deploy_key`
- `PROXMOX_USER`: `deploy`
- `PROXMOX_HOST`: `192.168.0.100`
- `PROXMOX_PASSWORD`: пароль для пользователя deploy (если используется)

### 5. Настройка переменных окружения

Создайте файл `.env` в корне проекта:

```bash
# База данных
POSTGRES_DB=paddleocr_db
POSTGRES_USER=paddleocr_user
POSTGRES_PASSWORD=your_secure_password

# Redis
REDIS_PASSWORD=your_redis_password

# API
API_SECRET_KEY=your_api_secret_key
JWT_SECRET_KEY=your_jwt_secret_key

# Мониторинг
GRAFANA_ADMIN_PASSWORD=your_grafana_password

# GPU настройки (если доступно)
CUDA_VISIBLE_DEVICES=0
```

### 6. Запуск сервисов

```bash
# Переход в директорию проекта
cd /opt/paddleocr-vl-pdf-extractor

# Запуск всех сервисов
docker-compose up -d

# Проверка состояния
docker-compose ps
```

### 7. Проверка работоспособности

```bash
# Проверка здоровья API Gateway
curl http://192.168.0.100:8080/health

# Проверка метрик Prometheus
curl http://192.168.0.100:9090/metrics

# Проверка Grafana
curl http://192.168.0.100:3000
```

## Настройка мониторинга

### Доступ к интерфейсам

- **API Gateway**: http://192.168.0.100:8080
- **Grafana**: http://192.168.0.100:3000 (admin/your_grafana_password)
- **Prometheus**: http://192.168.0.100:9090

### Настройка дашбордов в Grafana

1. Импортируйте дашборды из `config/grafana/dashboards/`
2. Настройте источники данных:
   - Prometheus: http://prometheus:9090
   - PostgreSQL: database:5432

## Использование API

### Загрузка PDF файла

```bash
curl -X POST \
  -F "file=@document.pdf" \
  http://192.168.0.100:8080/api/pdf/upload
```

### Проверка статуса обработки

```bash
curl http://192.168.0.100:8080/api/pdf/{task_id}/status
```

### Получение извлеченных таблиц

```bash
curl http://192.168.0.100:8080/api/pdf/{task_id}/tables
```

### Скачивание таблицы в XLSX

```bash
curl -O http://192.168.0.100:8080/api/pdf/{task_id}/download/{table_id}
```

## Обслуживание и мониторинг

### Полезные команды

```bash
# Просмотр логов всех сервисов
docker-compose logs -f

# Просмотр логов конкретного сервиса
docker-compose logs -f ocr-service

# Проверка состояния сервисов
./health-check.sh

# Обновление сервисов
./update.sh

# Создание бэкапа базы данных
./backup-db.sh
```

### Мониторинг ресурсов

```bash
# Использование ресурсов контейнерами
docker stats

# Использование диска
df -h

# Использование памяти
free -h

# Загрузка CPU
htop
```

### Автоматические задачи

Система настроена на выполнение следующих автоматических задач:

- **Очистка логов**: ежедневно в 2:00
- **Проверка здоровья**: каждые 5 минут
- **Бэкап БД**: ежедневно в 3:00
- **Очистка старых записей**: еженедельно

## Безопасность

### Настройки безопасности

1. **Firewall**: настроен UFW с ограниченным доступом
2. **Fail2ban**: защита от брутфорс атак
3. **SSH**: отключен root login, только ключи
4. **Docker**: контейнеры запускаются от непривилегированных пользователей

### Рекомендации

1. Регулярно обновляйте систему и Docker образы
2. Мониторьте логи на предмет подозрительной активности
3. Используйте сильные пароли для всех сервисов
4. Регулярно создавайте бэкапы базы данных

## Устранение неполадок

### Частые проблемы

1. **Сервис не запускается**:
   ```bash
   docker-compose logs [service_name]
   docker-compose restart [service_name]
   ```

2. **Нехватка памяти**:
   ```bash
   # Увеличьте лимиты в docker-compose.yml
   # Или добавьте swap файл
   ```

3. **Проблемы с GPU**:
   ```bash
   # Проверьте установку NVIDIA Docker
   nvidia-smi
   docker run --rm --gpus all nvidia/cuda:11.0-base nvidia-smi
   ```

4. **Проблемы с базой данных**:
   ```bash
   # Проверьте подключение
   docker-compose exec database psql -U paddleocr_user -d paddleocr_db
   ```

### Логи и диагностика

```bash
# Системные логи
journalctl -u docker

# Логи приложения
tail -f /var/log/paddleocr/health.log
tail -f /var/log/paddleocr/backup.log

# Проверка сетевых подключений
netstat -tulpn | grep :8080
```

## Масштабирование

### Горизонтальное масштабирование

Для увеличения производительности можно:

1. Запустить несколько экземпляров OCR сервиса
2. Использовать балансировщик нагрузки
3. Настроить кластер Redis
4. Использовать репликацию PostgreSQL

### Вертикальное масштабирование

1. Увеличить ресурсы сервера
2. Настроить GPU для ускорения OCR
3. Оптимизировать параметры Docker контейнеров

## Контакты и поддержка

- **Документация**: README.md
- **Логи**: /var/log/paddleocr/
- **Конфигурация**: /opt/paddleocr-vl-pdf-extractor/config/
- **Скрипты**: /opt/paddleocr-vl-pdf-extractor/scripts/
