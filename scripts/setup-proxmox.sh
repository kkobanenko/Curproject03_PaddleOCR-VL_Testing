#!/bin/bash

# Скрипт настройки ProxMox сервера для CI/CD
# Автор: AI Assistant
# Дата: $(date)

set -e  # Остановка при ошибке

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Функция для логирования
log() {
    echo -e "${BLUE}[$(date +'%Y-%m-%d %H:%M:%S')]${NC} $1"
}

error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

# Проверка прав root
if [[ $EUID -ne 0 ]]; then
   error "Этот скрипт должен быть запущен с правами root"
   exit 1
fi

log "Начинаем настройку ProxMox сервера для CI/CD..."

# Обновление системы
log "Обновление системы..."
apt update && apt upgrade -y

# Установка необходимых пакетов
log "Установка необходимых пакетов..."
apt install -y \
    curl \
    wget \
    git \
    unzip \
    htop \
    vim \
    nano \
    ufw \
    fail2ban \
    docker.io \
    docker-compose \
    postgresql-client \
    redis-tools \
    jq \
    openssh-server

# Настройка Docker
log "Настройка Docker..."
systemctl enable docker
systemctl start docker
usermod -aG docker root

# Создание пользователя для CI/CD
log "Создание пользователя для CI/CD..."
if ! id "deploy" &>/dev/null; then
    useradd -m -s /bin/bash deploy
    usermod -aG docker deploy
    success "Пользователь 'deploy' создан"
else
    warning "Пользователь 'deploy' уже существует"
fi

# Создание директорий для проекта
log "Создание директорий проекта..."
mkdir -p /opt/paddleocr-vl-pdf-extractor
mkdir -p /opt/backups/paddleocr
mkdir -p /var/log/paddleocr
chown -R deploy:deploy /opt/paddleocr-vl-pdf-extractor
chown -R deploy:deploy /opt/backups/paddleocr
chown -R deploy:deploy /var/log/paddleocr

# Настройка SSH
log "Настройка SSH..."
sed -i 's/#PermitRootLogin yes/PermitRootLogin no/' /etc/ssh/sshd_config
sed -i 's/#PasswordAuthentication yes/PasswordAuthentication no/' /etc/ssh/sshd_config
sed -i 's/#PubkeyAuthentication yes/PubkeyAuthentication yes/' /etc/ssh/sshd_config

# Создание директории для SSH ключей пользователя deploy
mkdir -p /home/deploy/.ssh
chmod 700 /home/deploy/.ssh
chown deploy:deploy /home/deploy/.ssh

systemctl restart ssh

# Настройка брандмауэра
log "Настройка брандмауэра..."
ufw --force enable
ufw allow ssh
ufw allow 8080/tcp  # API Gateway
ufw allow 3000/tcp  # Grafana
ufw allow 9090/tcp  # Prometheus
ufw allow 5432/tcp  # PostgreSQL (только для внутренней сети)
ufw allow 6379/tcp  # Redis (только для внутренней сети)

# Настройка fail2ban
log "Настройка fail2ban..."
cat > /etc/fail2ban/jail.local << EOF
[DEFAULT]
bantime = 3600
findtime = 600
maxretry = 3

[sshd]
enabled = true
port = ssh
logpath = /var/log/auth.log
maxretry = 3
EOF

systemctl enable fail2ban
systemctl start fail2ban

# Создание systemd сервиса для мониторинга
log "Создание systemd сервиса для мониторинга..."
cat > /etc/systemd/system/paddleocr-monitor.service << EOF
[Unit]
Description=PaddleOCR-VL PDF Extraction Monitor
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
ExecStart=/usr/bin/docker-compose -f /opt/paddleocr-vl-pdf-extractor/docker-compose.yml ps
RemainAfterExit=yes
User=deploy
Group=deploy

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable paddleocr-monitor

# Создание скрипта для автоматического обновления
log "Создание скрипта автоматического обновления..."
cat > /opt/paddleocr-vl-pdf-extractor/update.sh << 'EOF'
#!/bin/bash
set -e

cd /opt/paddleocr-vl-pdf-extractor

# Создание бэкапа перед обновлением
echo "Создание бэкапа..."
docker-compose exec -T database pg_dump -U paddleocr_user paddleocr_db > /opt/backups/paddleocr/backup_$(date +%Y%m%d_%H%M%S).sql

# Обновление кода
echo "Обновление кода..."
git pull origin main

# Обновление контейнеров
echo "Обновление контейнеров..."
docker-compose pull
docker-compose up -d --build

# Очистка неиспользуемых образов
echo "Очистка неиспользуемых образов..."
docker image prune -f

echo "Обновление завершено успешно!"
EOF

chmod +x /opt/paddleocr-vl-pdf-extractor/update.sh
chown deploy:deploy /opt/paddleocr-vl-pdf-extractor/update.sh

# Создание скрипта для мониторинга здоровья сервисов
log "Создание скрипта мониторинга..."
cat > /opt/paddleocr-vl-pdf-extractor/health-check.sh << 'EOF'
#!/bin/bash

cd /opt/paddleocr-vl-pdf-extractor

echo "=== Проверка состояния сервисов ==="
docker-compose ps

echo -e "\n=== Проверка здоровья API Gateway ==="
curl -f http://localhost:8080/health || echo "API Gateway недоступен"

echo -e "\n=== Использование ресурсов ==="
docker stats --no-stream --format "table {{.Container}}\t{{.CPUPerc}}\t{{.MemUsage}}"

echo -e "\n=== Использование диска ==="
df -h /opt/paddleocr-vl-pdf-extractor

echo -e "\n=== Логи последних ошибок ==="
docker-compose logs --tail=10 | grep -i error || echo "Ошибок не найдено"
EOF

chmod +x /opt/paddleocr-vl-pdf-extractor/health-check.sh
chown deploy:deploy /opt/paddleocr-vl-pdf-extractor/health-check.sh

# Настройка cron для автоматических задач
log "Настройка cron задач..."
cat > /etc/cron.d/paddleocr << EOF
# Автоматическая очистка логов (ежедневно в 2:00)
0 2 * * * deploy docker system prune -f >> /var/log/paddleocr/cleanup.log 2>&1

# Проверка здоровья сервисов (каждые 5 минут)
*/5 * * * * deploy /opt/paddleocr-vl-pdf-extractor/health-check.sh >> /var/log/paddleocr/health.log 2>&1

# Создание бэкапа базы данных (ежедневно в 3:00)
0 3 * * * deploy /opt/paddleocr-vl-pdf-extractor/backup-db.sh >> /var/log/paddleocr/backup.log 2>&1
EOF

# Создание скрипта для бэкапа базы данных
cat > /opt/paddleocr-vl-pdf-extractor/backup-db.sh << 'EOF'
#!/bin/bash
cd /opt/paddleocr-vl-pdf-extractor
docker-compose exec -T database pg_dump -U paddleocr_user paddleocr_db > /opt/backups/paddleocr/backup_$(date +%Y%m%d_%H%M%S).sql
# Удаление старых бэкапов (старше 7 дней)
find /opt/backups/paddleocr -name "backup_*.sql" -mtime +7 -delete
EOF

chmod +x /opt/paddleocr-vl-pdf-extractor/backup-db.sh
chown deploy:deploy /opt/paddleocr-vl-pdf-extractor/backup-db.sh

# Создание файла с инструкциями
log "Создание файла с инструкциями..."
cat > /opt/paddleocr-vl-pdf-extractor/SETUP_INSTRUCTIONS.md << 'EOF'
# Инструкции по настройке PaddleOCR-VL PDF Table Extraction

## Следующие шаги:

1. **Клонирование репозитория:**
   ```bash
   cd /opt/paddleocr-vl-pdf-extractor
   git clone <your-repository-url> .
   ```

2. **Настройка SSH ключей для пользователя deploy:**
   ```bash
   # На локальной машине
   ssh-keygen -t rsa -b 4096 -f ~/.ssh/paddleocr_deploy_key
   
   # Копирование публичного ключа на сервер
   ssh-copy-id -i ~/.ssh/paddleocr_deploy_key.pub deploy@192.168.0.100
   ```

3. **Настройка GitHub Secrets:**
   - SSH_PRIVATE_KEY: содержимое ~/.ssh/paddleocr_deploy_key
   - PROXMOX_USER: deploy
   - PROXMOX_HOST: 192.168.0.100

4. **Запуск сервисов:**
   ```bash
   cd /opt/paddleocr-vl-pdf-extractor
   docker-compose up -d
   ```

5. **Проверка состояния:**
   ```bash
   ./health-check.sh
   ```

## Полезные команды:

- Обновление: `./update.sh`
- Проверка здоровья: `./health-check.sh`
- Просмотр логов: `docker-compose logs -f [service_name]`
- Остановка: `docker-compose down`
- Перезапуск: `docker-compose restart [service_name]`

## Порты:
- 8080: API Gateway
- 3000: Grafana (мониторинг)
- 9090: Prometheus (метрики)
- 5432: PostgreSQL (внутренний)
- 6379: Redis (внутренний)
EOF

chown deploy:deploy /opt/paddleocr-vl-pdf-extractor/SETUP_INSTRUCTIONS.md

# Финальная проверка
log "Выполнение финальной проверки..."
systemctl status docker > /dev/null && success "Docker запущен" || error "Docker не запущен"
systemctl status ssh > /dev/null && success "SSH запущен" || error "SSH не запущен"
systemctl status fail2ban > /dev/null && success "Fail2ban запущен" || error "Fail2ban не запущен"

# Вывод итоговой информации
echo -e "\n${GREEN}=== НАСТРОЙКА ЗАВЕРШЕНА ===${NC}"
echo -e "${BLUE}Сервер готов для CI/CD развертывания${NC}"
echo -e "${YELLOW}Следующие шаги:${NC}"
echo "1. Клонируйте репозиторий в /opt/paddleocr-vl-pdf-extractor"
echo "2. Настройте SSH ключи для пользователя 'deploy'"
echo "3. Добавьте секреты в GitHub"
echo "4. Запустите docker-compose up -d"
echo -e "\n${BLUE}Подробные инструкции:${NC} /opt/paddleocr-vl-pdf-extractor/SETUP_INSTRUCTIONS.md"
echo -e "\n${GREEN}Удачного развертывания!${NC}"
