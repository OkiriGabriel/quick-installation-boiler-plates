# Create a read-only MySQL user when the root password is unknown

Works on MySQL 8.0+ managed by systemd when you have `sudo` on the host but not the MySQL root password.

`--skip-networking` keeps the bypass window off the network. Restore normal auth as soon as the user exists.

## Steps

```bash
systemctl stop mysqld
systemctl set-environment MYSQLD_OPTS="--skip-grant-tables --skip-networking"
systemctl start mysqld
mysql -u root
```

```sql
FLUSH PRIVILEGES;
CREATE USER 'qa_user'@'%' IDENTIFIED BY 'YourSecurePassword!';
GRANT SELECT, SHOW VIEW ON *.* TO 'qa_user'@'%';
FLUSH PRIVILEGES;
EXIT;
```

Restrict to one database with `GRANT SELECT, SHOW VIEW ON your_database.* TO 'qa_user'@'%'`.

```bash
systemctl unset-environment MYSQLD_OPTS
systemctl restart mysqld
```

Store the new password in your password manager. Verify with `SHOW GRANTS FOR 'qa_user'@'%';` and confirm `CREATE DATABASE` is denied.
