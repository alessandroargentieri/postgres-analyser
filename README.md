# PostgreSQL Connection Speed Troubleshooting Guide

## 🚀 Quick Start (Environment Variables Approach)

### 1. Set Your Database Connection Information
```bash
export DB_HOST="your-k8s-postgres-host"
export DB_PORT="5432"
export DB_NAME="your-database"
export DB_USER="your-username"
export DB_PASSWORD="your-password"
```

### 2. Build the Troubleshooting Container
```bash
docker build -t postgres-troubleshoot .
```

### 3. Run Tests (Using Environment Variables)
Now you can run any test without specifying connection details each time:

```bash
# Basic connection speed test (recommended starting point)
docker run --rm --env-file <(env | grep DB_) postgres-troubleshoot \
  /opt/scripts/connection_speed_test.sh

# Network diagnostics
docker run --rm --env-file <(env | grep DB_) postgres-troubleshoot \
  /opt/scripts/network_diagnostics.sh

# Performance monitoring (60 seconds)
docker run --rm --env-file <(env | grep DB_) postgres-troubleshoot \
  python3 /opt/scripts/db_performance_monitor.py $DB_HOST

# Stress testing
docker run --rm --env-file <(env | grep DB_) postgres-troubleshoot \
  /opt/scripts/pgbench_stress_test.sh
```

## 📊 Understanding Your Test Results

### Connection Speed Test Results

The connection speed test provides easy-to-understand results:

- **🟢 HEALTHY**: All connections successful, average time < 500ms
- **🟡 ACCEPTABLE**: Minor issues detected, but functional  
- **🟠 CONCERNING**: Significant connection issues detected
- **🔴 CRITICAL**: Major connection problems need immediate attention

**What Each Test Means:**
1. **DNS Resolution**: How fast your computer can find the database server
2. **Network Connectivity**: Whether the database port is reachable
3. **Database Connection**: How long it takes to actually connect to PostgreSQL
4. **Connection Pool**: How well the database handles multiple connections
5. **Query Performance**: How fast simple queries execute

### Performance Monitor Results

The performance monitor gives you a health score out of 4:

- **4/4 (100%)**: 🟢 Excellent - Database is performing optimally
- **3/4 (75%)**: 🟡 Good - Mostly healthy with minor improvements needed
- **2/4 (50%)**: 🟠 Fair - Some performance issues to address
- **1/4 or 0/4**: 🔴 Poor - Significant problems requiring immediate attention

**Key Metrics Explained:**
- **Connection Time**: How long it takes to connect (< 200ms is good)
- **Connection Pool Usage**: How full your connection pool is (< 80% is healthy)
- **Cache Hit Ratio**: How often data is found in memory vs. disk (> 85% is good)
- **Performance Stability**: Whether response times are consistent

### Network Diagnostics Results

- **🟢 HEALTHY**: Excellent network connectivity
- **🟡 PARTIAL**: Network reachable but database port may be blocked
- **🔴 PROBLEMATIC**: Network connectivity issues detected

### Stress Test Results

The stress test evaluates transaction throughput (TPS) and response time:

**Transaction Throughput:**
- **🚀 Excellent**: ≥1000 TPS
- **✅ Good**: 500-999 TPS  
- **👍 Moderate**: 100-499 TPS
- **⚠️ Low**: 50-99 TPS
- **❌ Poor**: <50 TPS

**Response Time (Latency):**
- **🚀 Excellent**: ≤10ms average
- **✅ Good**: 10-50ms average
- **👍 Acceptable**: 50-100ms average
- **⚠️ High**: 100-200ms average
- **❌ Critical**: >200ms average

## 🔧 Detailed Troubleshooting

### If You Get Poor Results

**For Connection Issues (🔴 CRITICAL):**
1. Verify your database credentials are correct
2. Check if the database service is running
3. Test network connectivity: `ping your-database-host`
4. Check firewall rules and security groups

**For Slow Performance (🟠 CONCERNING):**
1. Monitor database server resources (CPU, memory, disk)
2. Check for long-running queries blocking connections
3. Review PostgreSQL configuration settings
4. Consider connection pooling optimization

**For High Connection Pool Usage (⚠️ WARNING):**
1. Check current connection limits: `SHOW max_connections;`
2. Look for idle connections that can be closed
3. Consider increasing max_connections if server has capacity
4. Implement connection pooling in your application

## 🐳 Using Docker Compose for Advanced Testing

### Start Complete Testing Environment
```bash
# This creates a local PostgreSQL for comparison
docker-compose up -d

# Connect to debug container
docker exec -it postgres-troubleshoot /bin/bash

# Inside container, compare local vs remote performance
/opt/scripts/connection_speed_test.sh  # Uses your environment variables
/opt/scripts/connection_speed_test.sh postgres-local 5432 testdb testuser testpass  # Tests local DB
```

### Copy Results Out of Container
```bash
# Copy performance results to your local machine
docker cp postgres-troubleshoot:/tmp/performance_results.json ./my_db_performance.json
```

## 🎯 Common Troubleshooting Scenarios

### Kubernetes-Specific Testing

#### Port Forward Testing
```bash
# From your local machine, create a port forward:
kubectl port-forward svc/your-postgres-service 5432:5432

# Update your environment variables to test against localhost:
export DB_HOST="localhost"
export DB_PORT="5432"

# Run tests against the port-forwarded connection
docker run --rm --network host --env-file <(env | grep DB_) postgres-troubleshoot \
  /opt/scripts/connection_speed_test.sh
```

#### Direct Pod Connection Testing
```bash
# Get pod name and create port forward
POSTGRES_POD=$(kubectl get pods -l app=postgres -o jsonpath='{.items[0].metadata.name}')
kubectl port-forward pod/$POSTGRES_POD 5432:5432

# Test in separate terminal with localhost settings
export DB_HOST="localhost"
docker run --rm --network host --env-file <(env | grep DB_) postgres-troubleshoot \
  /opt/scripts/connection_speed_test.sh
```

## 📈 Performance Benchmarks

### What to Expect

**Excellent Performance:**
- DNS resolution: < 50ms
- TCP connection: < 100ms
- PostgreSQL auth: < 200ms
- Total connection time: < 500ms
- Cache hit ratio: > 95%

**Acceptable Performance:**
- DNS resolution: < 200ms
- TCP connection: < 1000ms
- PostgreSQL auth: < 1000ms
- Total connection time: < 2000ms
- Cache hit ratio: > 85%

### When to Be Concerned

**Red Flags:**
- Connection success rate < 80%
- Average connection time > 2000ms
- Connection pool usage > 95%
- Cache hit ratio < 70%
- Transaction throughput < 50 TPS

## 🔍 Advanced Analysis

### Reading Detailed Results

All tests save detailed JSON results to `/tmp/performance_results.json` inside the container. Copy this file out for:

- Graphing performance over time
- Sharing with database administrators
- Historical performance comparisons
- Automated alerting integration

### SQL Queries for Manual Investigation

```sql
-- Check current connections
SELECT count(*), state FROM pg_stat_activity GROUP BY state;

-- Check connection limits
SELECT setting FROM pg_settings WHERE name = 'max_connections';

-- Find blocking queries
SELECT pid, state, query_start, query 
FROM pg_stat_activity 
WHERE state != 'idle' 
ORDER BY query_start;

-- Check database size and stats
SELECT 
    datname,
    pg_size_pretty(pg_database_size(datname)) as size,
    stats_reset
FROM pg_stat_database 
WHERE datname = current_database();
```

## 🚨 Emergency Troubleshooting

### Database Completely Unreachable

1. **Check DNS**: `nslookup your-database-host`
2. **Check Network**: `ping your-database-host`
3. **Check Port**: `telnet your-database-host 5432`
4. **Check Service**: Ask admin to verify PostgreSQL service status

### Database Reachable but Connection Fails

1. **Test Credentials**: Verify username/password/database name
2. **Check Auth Config**: Review pg_hba.conf settings
3. **Connection Limits**: May have hit max_connections
4. **SSL Issues**: Try with different sslmode settings

### Slow Performance

1. **Check Resources**: Monitor CPU, memory, disk I/O on database server
2. **Active Connections**: Look for connection pool exhaustion
3. **Query Analysis**: Check for long-running or blocking queries
4. **Configuration**: Review PostgreSQL performance settings

## 📚 Environment Variables Reference

```bash
# Required
export DB_HOST="your-postgres-hostname-or-ip"
export DB_NAME="your-database-name"
export DB_USER="your-username"
export DB_PASSWORD="your-password"

# Optional (with defaults)
export DB_PORT="5432"  # Default PostgreSQL port

# Alternative: Set PGPASSWORD instead of DB_PASSWORD
export PGPASSWORD="your-password"
```

## 🤝 Getting Help

If you encounter issues:

1. **Review test output**: The scripts provide detailed explanations of problems
2. **Check environment variables**: Ensure all required variables are set correctly
3. **Verify basic connectivity**: Can you ping the database host?
4. **Consult database logs**: Look for connection errors or resource issues
5. **Share results**: The JSON output files can be shared with database administrators

Remember: The scripts are designed to be self-explanatory, with clear indicators of what's working well (✅🟢) and what needs attention (⚠️🟠🔴❌).

# Probing from Kubernetes

```bash
$ kubectl -n mynamespace run probe --restart=Never --image=alessandroargentieri/postgres-troubleshoot:again -- bash -c 'tail -f /dev/null'
```