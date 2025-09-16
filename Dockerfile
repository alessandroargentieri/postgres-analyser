FROM postgres:15-alpine

# Install additional tools for network and database diagnostics
RUN apk add --no-cache \
    curl \
    wget \
    netcat-openbsd \
    tcpdump \
    bind-tools \
    iputils \
    iperf3 \
    htop \
    sysstat \
    strace \
    mtr \
    jq \
    python3 \
    py3-pip \
    build-base \
    bc

# Install Python packages for advanced testing
RUN pip3 install --break-system-packages psycopg2-binary

# Create scripts directory
RUN mkdir -p /opt/scripts

# Connection speed test script with environment variable support and user-friendly output
COPY <<EOF /opt/scripts/connection_speed_test.sh
#!/bin/bash
set -e

# Use environment variables with fallbacks to command line arguments
DB_HOST=\${DB_HOST:-\${1:-localhost}}
DB_PORT=\${DB_PORT:-\${2:-5432}}
DB_NAME=\${DB_NAME:-\${3:-postgres}}
DB_USER=\${DB_USER:-\${4:-postgres}}
DB_PASSWORD=\${DB_PASSWORD:-\${5:-}}

echo "🔍 PostgreSQL Connection Speed Test"
echo "============================================="
echo "🎯 Target: \$DB_HOST:\$DB_PORT"
echo "🗄️  Database: \$DB_NAME"
echo "👤 User: \$DB_USER"
echo "⏰ Timestamp: \$(date)"
echo

# Function to evaluate DNS resolution time
evaluate_dns_time() {
    local time_output=\$1
    local time_ms=\$(echo "\$time_output" | grep -o '[0-9]*m[0-9]*\\.[0-9]*s' | tail -1 | sed 's/[ms]/ /g' | awk '{print (\$1*60000 + \$2*1000)}')
    if [ -z "\$time_ms" ]; then
        time_ms=\$(echo "\$time_output" | grep -oE '([0-9]+\\.[0-9]+)' | tail -1 | awk '{print \$1*1000}')
    fi
    
    if [ ! -z "\$time_ms" ] && [ "\$(echo "\$time_ms < 50" | bc 2>/dev/null || echo 0)" = "1" ]; then
        echo "✅ EXCELLENT: DNS resolution took \${time_ms}ms (< 50ms is ideal)"
    elif [ ! -z "\$time_ms" ] && [ "\$(echo "\$time_ms < 200" | bc 2>/dev/null || echo 0)" = "1" ]; then
        echo "⚠️  ACCEPTABLE: DNS resolution took \${time_ms}ms (50-200ms is acceptable)"
    else
        echo "❌ SLOW: DNS resolution took \${time_ms}ms (> 200ms may indicate DNS issues)"
    fi
}

# Function to evaluate connection time
evaluate_connection_time() {
    local time_ms=\$1
    if [ "\$(echo "\$time_ms < 100" | bc 2>/dev/null || echo 0)" = "1" ]; then
        echo "✅ EXCELLENT: Connection established in \${time_ms}ms (< 100ms is excellent)"
    elif [ "\$(echo "\$time_ms < 500" | bc 2>/dev/null || echo 0)" = "1" ]; then
        echo "⚠️  ACCEPTABLE: Connection established in \${time_ms}ms (100-500ms is acceptable)"
    else
        echo "❌ SLOW: Connection established in \${time_ms}ms (> 500ms indicates performance issues)"
    fi
}

# Test DNS resolution
echo "1️⃣  DNS Resolution Test"
echo "------------------------"
dns_output=\$(timeout 10 time nslookup \$DB_HOST 2>&1)
if [ \$? -eq 0 ]; then
    echo "📍 DNS lookup successful"
    evaluate_dns_time "\$dns_output"
else
    echo "❌ DNS lookup failed - this will prevent database connections"
fi
echo

# Test network connectivity
echo "2️⃣  Network Connectivity Test"
echo "------------------------------"
conn_output=\$(timeout 10 time nc -zv \$DB_HOST \$DB_PORT 2>&1)
if [ \$? -eq 0 ]; then
    echo "🌐 Network connection successful to \$DB_HOST:\$DB_PORT"
    # Extract time if available
    time_info=\$(echo "\$conn_output" | grep -i "succeeded" || echo "Connection established")
    echo "✅ \$time_info"
else
    echo "❌ CRITICAL: Cannot reach \$DB_HOST:\$DB_PORT - check network connectivity, firewall rules, or service status"
fi
echo

# Test connection establishment time
echo "3️⃣  Database Connection Test (10 attempts)"
echo "--------------------------------------------"
successful_connections=0
total_time=0
failed_connections=0

for i in {1..10}; do
    start_time=\$(date +%s.%N)
    if timeout 10 psql -h \$DB_HOST -p \$DB_PORT -U \$DB_USER -d \$DB_NAME -c "SELECT 1;" > /dev/null 2>&1; then
        end_time=\$(date +%s.%N)
        duration=\$(echo "(\$end_time - \$start_time) * 1000" | bc)
        total_time=\$(echo "\$total_time + \$duration" | bc)
        successful_connections=\$((successful_connections + 1))
        printf "Attempt %2d: ✅ %6.2fms\\n" \$i \$duration
    else
        failed_connections=\$((failed_connections + 1))
        printf "Attempt %2d: ❌ FAILED\\n" \$i
    fi
done

echo
if [ \$successful_connections -gt 0 ]; then
    avg_time=\$(echo "\$total_time / \$successful_connections" | bc -l)
    printf "📊 SUCCESS RATE: %d/10 connections successful (%.0f%%)\\n" \$successful_connections \$(echo "\$successful_connections * 10" | bc)
    printf "⏱️  AVERAGE TIME: %.2fms\\n" \$avg_time
    evaluate_connection_time \$avg_time
else
    echo "❌ CRITICAL: All connection attempts failed!"
    echo "💡 RECOMMENDATIONS:"
    echo "   - Verify database credentials (user: \$DB_USER)"
    echo "   - Check if database '\$DB_NAME' exists"
    echo "   - Ensure PostgreSQL service is running"
    echo "   - Verify pg_hba.conf allows connections from your location"
fi
echo

# Test connection pool behavior
echo "4️⃣  Connection Pool Test (5 concurrent connections)"
echo "---------------------------------------------------"
echo "🔄 Testing how the database handles multiple simultaneous connections..."
start_pool_test=\$(date +%s)
for i in {1..5}; do
    (
        start_time=\$(date +%s.%N)
        if psql -h \$DB_HOST -p \$DB_PORT -U \$DB_USER -d \$DB_NAME -c "SELECT pg_sleep(2), \$i as connection_id;" > /dev/null 2>&1; then
            end_time=\$(date +%s.%N)
            duration=\$(echo "(\$end_time - \$start_time) * 1000" | bc)
            printf "Connection %d: ✅ Completed in %.2fms\\n" \$i \$duration
        else
            printf "Connection %d: ❌ Failed\\n" \$i
        fi
    ) &
done
wait
end_pool_test=\$(date +%s)
pool_duration=\$((end_pool_test - start_pool_test))

if [ \$pool_duration -lt 5 ]; then
    echo "✅ EXCELLENT: Concurrent connections handled efficiently (\${pool_duration}s total)"
else
    echo "⚠️  WARNING: Concurrent connections took \${pool_duration}s (may indicate connection pool limits)"
fi
echo

# Test query performance
echo "5️⃣  Database Query Performance Test"
echo "------------------------------------"
query_start=\$(date +%s.%N)
query_result=\$(psql -h \$DB_HOST -p \$DB_PORT -U \$DB_USER -d \$DB_NAME -t -c "
    SELECT 
        version() as pg_version,
        current_database() as database,
        current_user as user,
        inet_server_addr() as server_ip,
        inet_server_port() as server_port;
" 2>&1)
query_end=\$(date +%s.%N)

if [ \$? -eq 0 ]; then
    query_time=\$(echo "(\$query_end - \$query_start) * 1000" | bc)
    printf "✅ Query executed successfully in %.2fms\\n" \$query_time
    echo "📋 Database Information:"
    echo "\$query_result" | sed 's/^/   /'
    
    if [ "\$(echo "\$query_time < 100" | bc 2>/dev/null || echo 0)" = "1" ]; then
        echo "🚀 EXCELLENT: Query performance is very fast"
    elif [ "\$(echo "\$query_time < 1000" | bc 2>/dev/null || echo 0)" = "1" ]; then
        echo "👍 GOOD: Query performance is acceptable"
    else
        echo "⚠️  SLOW: Query took over 1 second, may indicate performance issues"
    fi
else
    echo "❌ Query failed: \$query_result"
fi
echo

echo "🎉 PostgreSQL Connection Speed Test Complete!"
echo "=============================================="

# Final summary
if [ \$successful_connections -eq 10 ] && [ "\$(echo "\$avg_time < 500" | bc 2>/dev/null || echo 0)" = "1" ]; then
    echo "🟢 OVERALL RESULT: HEALTHY - Your database connection is performing well"
elif [ \$successful_connections -ge 8 ]; then
    echo "🟡 OVERALL RESULT: ACCEPTABLE - Some minor issues detected, but connection is functional"
elif [ \$successful_connections -ge 5 ]; then
    echo "🟠 OVERALL RESULT: CONCERNING - Significant connection issues detected"
else
    echo "🔴 OVERALL RESULT: CRITICAL - Major connection problems require immediate attention"
fi
echo
EOF

# Network diagnostics script with environment variable support and user-friendly output
COPY <<EOF /opt/scripts/network_diagnostics.sh
#!/bin/bash
set -e

# Use environment variables with fallbacks to command line arguments
DB_HOST=\${DB_HOST:-\${1:-localhost}}
DB_PORT=\${DB_PORT:-\${2:-5432}}

echo "🌐 Network Diagnostics for PostgreSQL Connection"
echo "================================================="
echo "🎯 Target: \$DB_HOST:\$DB_PORT"
echo "⏰ Timestamp: \$(date)"
echo

# Function to evaluate ping results
evaluate_ping() {
    local avg_time=\$1
    local packet_loss=\$2
    
    if [ "\$packet_loss" = "0" ]; then
        if [ "\$(echo "\$avg_time < 10" | bc 2>/dev/null || echo 0)" = "1" ]; then
            echo "🚀 EXCELLENT: No packet loss, average latency \${avg_time}ms (< 10ms is exceptional)"
        elif [ "\$(echo "\$avg_time < 50" | bc 2>/dev/null || echo 0)" = "1" ]; then
            echo "✅ GOOD: No packet loss, average latency \${avg_time}ms (< 50ms is good)"
        elif [ "\$(echo "\$avg_time < 100" | bc 2>/dev/null || echo 0)" = "1" ]; then
            echo "⚠️  ACCEPTABLE: No packet loss, average latency \${avg_time}ms (< 100ms is acceptable)"
        else
            echo "❌ SLOW: No packet loss, but high latency \${avg_time}ms (may affect performance)"
        fi
    elif [ "\$(echo "\$packet_loss < 5" | bc 2>/dev/null || echo 0)" = "1" ]; then
        echo "⚠️  WARNING: \${packet_loss}% packet loss detected (< 5% is usually acceptable)"
    else
        echo "❌ CRITICAL: \${packet_loss}% packet loss detected (> 5% indicates network issues)"
    fi
}

# Ping test
echo "1️⃣  Network Latency Test (10 packets)"
echo "--------------------------------------"
ping_output=\$(ping -c 10 \$DB_HOST 2>&1)
if [ \$? -eq 0 ]; then
    avg_time=\$(echo "\$ping_output" | grep "avg" | awk -F'/' '{print \$5}' | head -1)
    packet_loss=\$(echo "\$ping_output" | grep "packet loss" | awk '{print \$6}' | sed 's/%//')
    
    echo "📊 Ping Results Summary:"
    echo "   • Average latency: \${avg_time}ms"
    echo "   • Packet loss: \${packet_loss}%"
    evaluate_ping "\$avg_time" "\$packet_loss"
else
    echo "❌ CRITICAL: Ping failed - host \$DB_HOST is unreachable"
    echo "💡 This indicates a fundamental network connectivity issue"
fi
echo

# Traceroute
echo "2️⃣  Network Path Analysis"
echo "-------------------------"
echo "🔍 Analyzing network path to \$DB_HOST (this may take a moment)..."
mtr_output=\$(mtr --report --report-cycles 3 \$DB_HOST 2>&1)
if [ \$? -eq 0 ]; then
    echo "✅ Network path analysis completed"
    hop_count=\$(echo "\$mtr_output" | grep -c "^\s*[0-9]")
    echo "📊 Network hops to destination: \$hop_count"
    
    if [ \$hop_count -lt 10 ]; then
        echo "✅ GOOD: Direct network path (\$hop_count hops)"
    elif [ \$hop_count -lt 20 ]; then
        echo "⚠️  MODERATE: Moderate network path (\$hop_count hops)"
    else
        echo "❌ COMPLEX: Complex network path (\$hop_count hops - may increase latency)"
    fi
    
    echo "📋 Detailed path analysis:"
    echo "\$mtr_output" | sed 's/^/   /'
else
    echo "⚠️  WARNING: Network path analysis failed - traceroute may be blocked"
fi
echo

# Port connectivity with timing
echo "3️⃣  Database Port Connectivity Test"
echo "------------------------------------"
start_time=\$(date +%s.%N)
port_output=\$(timeout 10 nc -zv \$DB_HOST \$DB_PORT 2>&1)
end_time=\$(date +%s.%N)

if [ \$? -eq 0 ]; then
    connect_time=\$(echo "(\$end_time - \$start_time) * 1000" | bc)
    printf "✅ Port \$DB_PORT is OPEN and accessible in %.2fms\\n" \$connect_time
    
    if [ "\$(echo "\$connect_time < 100" | bc 2>/dev/null || echo 0)" = "1" ]; then
        echo "🚀 EXCELLENT: Very fast port connection"
    elif [ "\$(echo "\$connect_time < 1000" | bc 2>/dev/null || echo 0)" = "1" ]; then
        echo "✅ GOOD: Acceptable port connection time"
    else
        echo "⚠️  SLOW: Port connection is slow, may indicate network congestion"
    fi
else
    echo "❌ CRITICAL: Port \$DB_PORT is CLOSED or FILTERED"
    echo "💡 POSSIBLE CAUSES:"
    echo "   - PostgreSQL service is not running"
    echo "   - Firewall blocking port \$DB_PORT"
    echo "   - Service running on different port"
    echo "   - Network security groups/ACLs blocking access"
fi
echo

# Additional network diagnostics
echo "4️⃣  Advanced Network Analysis"
echo "------------------------------"
echo "🔍 Checking for common network issues..."

# Check if we can resolve the hostname to multiple IPs (load balancer)
resolved_ips=\$(nslookup \$DB_HOST 2>/dev/null | grep "Address" | grep -v "#" | wc -l)
if [ \$resolved_ips -gt 1 ]; then
    echo "🔄 LOAD BALANCER DETECTED: \$DB_HOST resolves to \$resolved_ips IP addresses"
    echo "   This indicates a load-balanced setup which is good for availability"
elif [ \$resolved_ips -eq 1 ]; then
    echo "🎯 SINGLE TARGET: \$DB_HOST resolves to one IP address"
else
    echo "❌ DNS ISSUE: Unable to resolve \$DB_HOST to any IP addresses"
fi

# Check for IPv6 vs IPv4
ipv4_check=\$(nslookup \$DB_HOST 2>/dev/null | grep -E "Address.*[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}")
ipv6_check=\$(nslookup \$DB_HOST 2>/dev/null | grep -E "Address.*:")

if [ ! -z "\$ipv4_check" ] && [ ! -z "\$ipv6_check" ]; then
    echo "🌐 DUAL STACK: Host supports both IPv4 and IPv6"
elif [ ! -z "\$ipv4_check" ]; then
    echo "📡 IPv4 ONLY: Host uses IPv4 addressing"
elif [ ! -z "\$ipv6_check" ]; then
    echo "📡 IPv6 ONLY: Host uses IPv6 addressing"
fi
echo

echo "🎉 Network Diagnostics Complete!"
echo "================================="

# Final network assessment
if echo "\$ping_output" | grep -q "0% packet loss" && [ \$? -eq 0 ] 2>/dev/null; then
    if echo "\$port_output" | grep -q "succeeded" 2>/dev/null; then
        echo "🟢 OVERALL NETWORK STATUS: HEALTHY - Network connectivity to \$DB_HOST:\$DB_PORT is excellent"
    else
        echo "🟡 OVERALL NETWORK STATUS: PARTIAL - Network reachable but database port may be blocked"
    fi
else
    echo "🔴 OVERALL NETWORK STATUS: PROBLEMATIC - Network connectivity issues detected"
fi
echo
EOF

# Performance monitoring script with environment variable support
COPY <<EOF /opt/scripts/db_performance_monitor.py
#!/usr/bin/env python3
import psycopg2
import time
import json
import sys
import os
from datetime import datetime

def format_size(bytes):
    """Convert bytes to human readable format"""
    for unit in ['B', 'KB', 'MB', 'GB']:
        if bytes < 1024.0:
            return f"{bytes:.2f} {unit}"
        bytes /= 1024.0
    return f"{bytes:.2f} TB"

def print_user_friendly_results(results):
    """Print results in a user-friendly format"""
    if not results:
        print("❌ No performance data collected")
        return
    
    print("\\n📊 Database Performance Analysis")
    print("=" * 50)
    
    # Calculate statistics
    conn_times = [r['connection_time_ms'] for r in results]
    avg_conn_time = sum(conn_times) / len(conn_times)
    max_conn_time = max(conn_times)
    min_conn_time = min(conn_times)
    
    connection_counts = [r['total_connections'] for r in results]
    avg_connections = sum(connection_counts) / len(connection_counts)
    max_connections_limit = results[0]['max_connections']
    
    cache_ratios = [r['cache_hit_ratio'] for r in results if r['cache_hit_ratio'] > 0]
    avg_cache_ratio = sum(cache_ratios) / len(cache_ratios) if cache_ratios else 0
    
    # Connection Performance Analysis
    print("🔌 CONNECTION PERFORMANCE:")
    print(f"   • Average connection time: {avg_conn_time:.2f}ms")
    print(f"   • Fastest connection: {min_conn_time:.2f}ms")
    print(f"   • Slowest connection: {max_conn_time:.2f}ms")
    
    if avg_conn_time < 50:
        print("   ✅ EXCELLENT: Very fast connection establishment")
    elif avg_conn_time < 200:
        print("   👍 GOOD: Acceptable connection performance")
    elif avg_conn_time < 500:
        print("   ⚠️  ACCEPTABLE: Connection time is manageable but could be better")
    else:
        print("   ❌ SLOW: Connection establishment is taking too long")
    print()
    
    # Connection Pool Analysis
    print("🏊 CONNECTION POOL ANALYSIS:")
    print(f"   • Average active connections: {avg_connections:.1f}")
    print(f"   • Maximum connection limit: {max_connections_limit}")
    print(f"   • Average pool usage: {(avg_connections/max_connections_limit)*100:.1f}%")
    
    pool_usage_pct = (avg_connections / max_connections_limit) * 100
    if pool_usage_pct < 50:
        print("   ✅ HEALTHY: Connection pool has plenty of capacity")
    elif pool_usage_pct < 80:
        print("   ⚠️  MODERATE: Connection pool usage is moderate - monitor closely")
    elif pool_usage_pct < 95:
        print("   🟠 HIGH: Connection pool usage is high - consider scaling")
    else:
        print("   ❌ CRITICAL: Connection pool is nearly exhausted!")
    print()
    
    # Database Performance Analysis
    if avg_cache_ratio > 0:
        print("💾 DATABASE PERFORMANCE:")
        print(f"   • Average cache hit ratio: {avg_cache_ratio:.1f}%")
        
        if avg_cache_ratio >= 95:
            print("   🚀 EXCELLENT: Cache hit ratio is optimal")
        elif avg_cache_ratio >= 85:
            print("   ✅ GOOD: Cache hit ratio is healthy")
        elif avg_cache_ratio >= 70:
            print("   ⚠️  ACCEPTABLE: Cache hit ratio could be improved")
        else:
            print("   ❌ POOR: Low cache hit ratio indicates performance issues")
        print()
    
    # Database Size Info
    if 'db_size_mb' in results[0] and results[0]['db_size_mb'] > 0:
        db_size = results[0]['db_size_mb']
        print("💽 DATABASE INFORMATION:")
        print(f"   • Database size: {format_size(db_size * 1024 * 1024)}")
        if db_size < 100:
            print("   📦 SMALL: Small database - performance should be optimal")
        elif db_size < 1000:
            print("   📊 MEDIUM: Medium-sized database - monitor query performance")
        else:
            print("   🏗️  LARGE: Large database - ensure proper indexing and maintenance")
        print()
    
    # Time-based analysis
    monitoring_duration = len(results) * 5  # 5 seconds between each measurement
    print("⏱️  MONITORING SUMMARY:")
    print(f"   • Monitoring duration: {monitoring_duration} seconds")
    print(f"   • Data points collected: {len(results)}")
    print(f"   • Measurements per minute: {60/5:.0f}")
    print()
    
    # Overall health assessment
    print("🏥 OVERALL DATABASE HEALTH:")
    health_score = 0
    max_score = 4
    
    if avg_conn_time < 200:
        health_score += 1
        print("   ✅ Connection performance: GOOD")
    else:
        print("   ❌ Connection performance: NEEDS IMPROVEMENT")
    
    if pool_usage_pct < 80:
        health_score += 1
        print("   ✅ Connection pool usage: HEALTHY")
    else:
        print("   ❌ Connection pool usage: HIGH")
    
    if avg_cache_ratio >= 85 or avg_cache_ratio == 0:  # 0 means we couldn't measure
        health_score += 1
        print("   ✅ Database performance: GOOD")
    else:
        print("   ❌ Database performance: NEEDS IMPROVEMENT")
    
    # Stability check (connection time variance)
    conn_time_variance = max(conn_times) - min(conn_times)
    if conn_time_variance < 100:  # Less than 100ms variance
        health_score += 1
        print("   ✅ Performance stability: STABLE")
    else:
        print("   ❌ Performance stability: UNSTABLE")
    
    health_percentage = (health_score / max_score) * 100
    print(f"\\n🎯 HEALTH SCORE: {health_score}/{max_score} ({health_percentage:.0f}%)")
    
    if health_score == max_score:
        print("🟢 EXCELLENT: Your database is performing optimally!")
    elif health_score >= 3:
        print("🟡 GOOD: Database performance is mostly healthy with minor areas for improvement")
    elif health_score >= 2:
        print("🟠 FAIR: Database has some performance issues that should be addressed")
    else:
        print("🔴 POOR: Database has significant performance problems requiring immediate attention")

def monitor_connections(host, port, database, user, password, duration=60):
    """Monitor PostgreSQL connections and performance metrics"""
    
    # Use environment variables if parameters are not provided or are empty
    host = host or os.getenv('DB_HOST', 'localhost')
    port = port or os.getenv('DB_PORT', '5432')
    database = database or os.getenv('DB_NAME', 'postgres')
    user = user or os.getenv('DB_USER', 'postgres')
    password = password or os.getenv('DB_PASSWORD', '')
    
    conn_params = {
        'host': host,
        'port': port,
        'database': database,
        'user': user,
        'password': password
    }
    
    results = []
    start_time = time.time()
    
    print(f"🔍 Monitoring PostgreSQL performance for {duration} seconds...")
    print(f"📍 Target: {host}:{port}/{database}")
    print(f"👤 User: {user}")
    print(f"⏰ Started: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
    print()
    
    measurement_count = 0
    while time.time() - start_time < duration:
        measurement_count += 1
        try:
            # Measure connection time
            conn_start = time.time()
            conn = psycopg2.connect(**conn_params)
            conn_time = time.time() - conn_start
            
            cur = conn.cursor()
            
            # Get connection stats
            cur.execute("""
                SELECT 
                    (SELECT count(*) FROM pg_stat_activity) as total_connections,
                    (SELECT count(*) FROM pg_stat_activity WHERE state = 'active') as active_connections,
                    (SELECT count(*) FROM pg_stat_activity WHERE state = 'idle') as idle_connections,
                    (SELECT setting::int FROM pg_settings WHERE name = 'max_connections') as max_connections
            """)
            
            stats = cur.fetchone()
            
            # Get database performance metrics
            cur.execute("""
                SELECT 
                    pg_database_size(current_database()) as db_size_bytes,
                    (SELECT sum(tup_returned) FROM pg_stat_database WHERE datname = current_database()) as tuples_returned,
                    (SELECT sum(tup_fetched) FROM pg_stat_database WHERE datname = current_database()) as tuples_fetched,
                    (SELECT sum(blks_read) FROM pg_stat_database WHERE datname = current_database()) as blocks_read,
                    (SELECT sum(blks_hit) FROM pg_stat_database WHERE datname = current_database()) as blocks_hit
            """)
            
            perf_stats = cur.fetchone()
            
            result = {
                'timestamp': datetime.now().isoformat(),
                'connection_time_ms': round(conn_time * 1000, 2),
                'total_connections': stats[0],
                'active_connections': stats[1],
                'idle_connections': stats[2],
                'max_connections': stats[3],
                'connection_usage_pct': round((stats[0] / stats[3]) * 100, 2),
                'db_size_mb': round(perf_stats[0] / 1024 / 1024, 2) if perf_stats[0] else 0,
                'cache_hit_ratio': round((perf_stats[4] / (perf_stats[3] + perf_stats[4])) * 100, 2) if (perf_stats[3] and perf_stats[4] and (perf_stats[3] + perf_stats[4]) > 0) else 0
            }
            
            results.append(result)
            
            # Real-time feedback
            print(f"📊 Measurement {measurement_count:2d}: Connection={result['connection_time_ms']:6.2f}ms, "
                  f"Active Connections={result['active_connections']:2d}/{result['max_connections']:3d}, "
                  f"Usage={result['connection_usage_pct']:5.1f}%")
            
            cur.close()
            conn.close()
            
            time.sleep(5)  # Wait 5 seconds between checks
            
        except Exception as e:
            print(f"❌ Error during measurement {measurement_count}: {e}")
            time.sleep(5)
    
    # Print user-friendly analysis
    print_user_friendly_results(results)
    
    # Save detailed results
    try:
        os.makedirs('/tmp', exist_ok=True)
        with open('/tmp/performance_results.json', 'w') as f:
            json.dump(results, f, indent=2)
        print(f"\\n💾 Detailed results saved to /tmp/performance_results.json")
        print(f"📁 You can copy this file out of the container for further analysis")
    except Exception as e:
        print(f"⚠️  Could not save detailed results: {e}")

if __name__ == "__main__":
    # Handle both command line arguments and environment variables
    host = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else None
    port = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else None
    database = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else None
    user = sys.argv[4] if len(sys.argv) > 4 and sys.argv[4] else None
    password = sys.argv[5] if len(sys.argv) > 5 and sys.argv[5] else None
    duration = int(sys.argv[6]) if len(sys.argv) > 6 else 60
    
    # Check if we have enough information from either args or env vars
    final_host = host or os.getenv('DB_HOST')
    final_user = user or os.getenv('DB_USER')
    final_database = database or os.getenv('DB_NAME')
    
    if not final_host or not final_user or not final_database:
        print("❌ ERROR: Missing required database connection information")
        print("\\n📝 Usage:")
        print("   python3 db_performance_monitor.py <host> <port> <database> <user> <password> [duration]")
        print("\\n🌍 OR set environment variables:")
        print("   export DB_HOST=your-host")
        print("   export DB_PORT=5432") 
        print("   export DB_NAME=your-database")
        print("   export DB_USER=your-username")
        print("   export DB_PASSWORD=your-password")
        print("   python3 db_performance_monitor.py [duration]")
        sys.exit(1)
    
    monitor_connections(host, port, database, user, password, duration)
EOF

# pgbench stress test script with environment variable support
COPY <<EOF /opt/scripts/pgbench_stress_test.sh
#!/bin/bash
set -e

# Use environment variables with fallbacks to command line arguments
DB_HOST=\${DB_HOST:-\${1:-localhost}}
DB_PORT=\${DB_PORT:-\${2:-5432}}
DB_NAME=\${DB_NAME:-\${3:-postgres}}
DB_USER=\${DB_USER:-\${4:-postgres}}
DB_PASSWORD=\${DB_PASSWORD:-\${5:-}}
CLIENTS=\${6:-10}
THREADS=\${7:-4}
DURATION=\${8:-60}

echo "🚀 PostgreSQL Stress Test with pgbench"
echo "========================================"
echo "🎯 Target: \$DB_HOST:\$DB_PORT/\$DB_NAME"
echo "👤 User: \$DB_USER"
echo "⚙️  Configuration:"
echo "   • Concurrent clients: \$CLIENTS"
echo "   • Worker threads: \$THREADS" 
echo "   • Test duration: \${DURATION} seconds"
echo "⏰ Started: \$(date)"
echo

# Function to evaluate TPS results
evaluate_tps() {
    local tps=\$1
    local clients=\$2
    local tps_per_client=\$(echo "scale=2; \$tps / \$clients" | bc)
    
    echo "📊 PERFORMANCE ANALYSIS:"
    printf "   • Total TPS: %.2f transactions per second\\n" \$tps
    printf "   • TPS per client: %.2f transactions per second\\n" \$tps_per_client
    
    if [ "\$(echo "\$tps >= 1000" | bc)" = "1" ]; then
        echo "   🚀 EXCELLENT: Very high transaction throughput (≥1000 TPS)"
    elif [ "\$(echo "\$tps >= 500" | bc)" = "1" ]; then
        echo "   ✅ GOOD: High transaction throughput (500-999 TPS)"
    elif [ "\$(echo "\$tps >= 100" | bc)" = "1" ]; then
        echo "   👍 MODERATE: Acceptable transaction throughput (100-499 TPS)"
    elif [ "\$(echo "\$tps >= 50" | bc)" = "1" ]; then
        echo "   ⚠️  LOW: Below optimal transaction throughput (50-99 TPS)"
    else
        echo "   ❌ POOR: Very low transaction throughput (<50 TPS)"
    fi
}

# Function to evaluate latency results
evaluate_latency() {
    local avg_latency=\$1
    local max_latency=\$2
    
    echo "⏱️  LATENCY ANALYSIS:"
    printf "   • Average latency: %.3fms\\n" \$avg_latency
    printf "   • Maximum latency: %.3fms\\n" \$max_latency
    
    if [ "\$(echo "\$avg_latency <= 10" | bc)" = "1" ]; then
        echo "   🚀 EXCELLENT: Very low average latency (≤10ms)"
    elif [ "\$(echo "\$avg_latency <= 50" | bc)" = "1" ]; then
        echo "   ✅ GOOD: Low average latency (10-50ms)"
    elif [ "\$(echo "\$avg_latency <= 100" | bc)" = "1" ]; then
        echo "   👍 ACCEPTABLE: Moderate average latency (50-100ms)"
    elif [ "\$(echo "\$avg_latency <= 200" | bc)" = "1" ]; then
        echo "   ⚠️  HIGH: High average latency (100-200ms)"
    else
        echo "   ❌ CRITICAL: Very high average latency (>200ms)"
    fi
    
    if [ "\$(echo "\$max_latency <= 100" | bc)" = "1" ]; then
        echo "   ✅ Consistent performance: Maximum latency is acceptable"
    elif [ "\$(echo "\$max_latency <= 500" | bc)" = "1" ]; then
        echo "   ⚠️  Moderate spikes: Some higher latency spikes detected"
    else
        echo "   ❌ High variability: Significant latency spikes detected"
    fi
}

# Check if pgbench is available
if ! command -v pgbench &> /dev/null; then
    echo "❌ ERROR: pgbench is not available in this container"
    echo "💡 pgbench comes with PostgreSQL client tools"
    exit 1
fi

# Test basic connectivity first
echo "🔍 Pre-flight Connection Test"
echo "-----------------------------"
if timeout 10 psql -h \$DB_HOST -p \$DB_PORT -U \$DB_USER -d \$DB_NAME -c "SELECT 1;" > /dev/null 2>&1; then
    echo "✅ Database connection successful"
else
    echo "❌ CRITICAL: Cannot connect to database"
    echo "💡 RECOMMENDATIONS:"
    echo "   - Verify database credentials (user: \$DB_USER, database: \$DB_NAME)"
    echo "   - Check if PostgreSQL service is running at \$DB_HOST:\$DB_PORT"
    echo "   - Ensure network connectivity"
    exit 1
fi
echo

# Initialize pgbench tables (if they don't exist)
echo "🛠️  Database Preparation"
echo "------------------------"
echo "Initializing pgbench test tables (scale factor: 1)..."
init_output=\$(pgbench -h \$DB_HOST -p \$DB_PORT -U \$DB_USER -d \$DB_NAME -i -s 1 2>&1)
if [ \$? -eq 0 ]; then
    echo "✅ Test tables initialized successfully"
    echo "📋 Created tables: pgbench_accounts, pgbench_branches, pgbench_history, pgbench_tellers"
else
    if echo "\$init_output" | grep -q "already exists"; then
        echo "✅ Test tables already exist, proceeding with stress test"
    else
        echo "⚠️  WARNING: Table initialization had issues:"
        echo "\$init_output" | sed 's/^/   /'
        echo "🔄 Attempting to continue with existing tables..."
    fi
fi
echo

# Run the stress test
echo "🏋️  Running Stress Test"
echo "======================="
echo "⚡ Starting intensive database workload..."
echo "📊 Progress reports every 5 seconds"
echo

# Capture start time for our own calculations
test_start=\$(date +%s)

# Run pgbench and capture output
pgbench_output=\$(pgbench -h \$DB_HOST -p \$DB_PORT -U \$DB_USER -d \$DB_NAME \\
    -c \$CLIENTS \\
    -j \$THREADS \\
    -T \$DURATION \\
    -P 5 \\
    --report-latencies 2>&1)

test_end=\$(date +%s)
actual_duration=\$((test_end - test_start))

echo
echo "🎉 Stress Test Completed!"
echo "========================="
echo "⏰ Actual test duration: \${actual_duration} seconds"

if [ \$? -eq 0 ]; then
    echo "✅ Stress test completed successfully"
    echo
    
    # Parse results for user-friendly display
    echo "📊 DETAILED RESULTS ANALYSIS:"
    echo "=============================="
    
    # Extract key metrics from pgbench output
    tps=\$(echo "\$pgbench_output" | grep "tps = " | awk '{print \$3}')
    avg_latency=\$(echo "\$pgbench_output" | grep "latency average" | awk '{print \$4}')
    max_latency=\$(echo "\$pgbench_output" | grep "latency stddev" | awk '{print \$4}')
    
    if [ ! -z "\$tps" ]; then
        evaluate_tps \$tps \$CLIENTS
        echo
    fi
    
    if [ ! -z "\$avg_latency" ]; then
        # Extract max latency from a different line if available
        max_lat=\$(echo "\$pgbench_output" | grep -E "(maximum|max)" | awk '{print \$NF}' | head -1)
        if [ -z "\$max_lat" ]; then
            max_lat=\$avg_latency  # Fallback
        fi
        evaluate_latency \$avg_latency \$max_lat
        echo
    fi
    
    # Connection and scaling analysis
    echo "🔗 CONNECTION SCALING ANALYSIS:"
    if [ \$CLIENTS -le 10 ]; then
        echo "   📊 Light load test (\$CLIENTS clients) - good for baseline performance"
    elif [ \$CLIENTS -le 50 ]; then
        echo "   📈 Moderate load test (\$CLIENTS clients) - simulates normal application usage"
    elif [ \$CLIENTS -le 100 ]; then
        echo "   🔥 Heavy load test (\$CLIENTS clients) - simulates peak application usage"
    else
        echo "   💥 Extreme load test (\$CLIENTS clients) - stress testing connection limits"
    fi
    
    if [ \$THREADS -gt \$CLIENTS ]; then
        echo "   ⚠️  WARNING: More threads (\$THREADS) than clients (\$CLIENTS) - threads will be idle"
    elif [ \$THREADS -eq \$CLIENTS ]; then
        echo "   ✅ Optimal threading: One thread per client"
    else
        echo "   👍 Efficient threading: \$THREADS threads managing \$CLIENTS clients"
    fi
    echo
    
    # Overall assessment
    echo "🏥 OVERALL STRESS TEST ASSESSMENT:"
    if [ ! -z "\$tps" ] && [ ! -z "\$avg_latency" ]; then
        if [ "\$(echo "\$tps >= 500 && \$avg_latency <= 50" | bc)" = "1" ]; then
            echo "🟢 EXCELLENT: Database handles stress very well - high throughput with low latency"
        elif [ "\$(echo "\$tps >= 100 && \$avg_latency <= 100" | bc)" = "1" ]; then
            echo "🟡 GOOD: Database performance under stress is acceptable"
        elif [ "\$(echo "\$tps >= 50 && \$avg_latency <= 200" | bc)" = "1" ]; then
            echo "🟠 FAIR: Database shows some stress under load - consider optimization"
        else
            echo "🔴 CONCERNING: Database struggles under stress - performance tuning recommended"
        fi
    else
        echo "⚠️  Results parsing incomplete - check detailed output below"
    fi
    echo
    
    # Display raw pgbench output for reference
    echo "📋 DETAILED PGBENCH OUTPUT:"
    echo "============================="
    echo "\$pgbench_output"
    
else
    echo "❌ FAILED: Stress test encountered errors"
    echo "🔍 Error details:"
    echo "\$pgbench_output" | sed 's/^/   /'
    echo
    echo "💡 COMMON CAUSES OF FAILURES:"
    echo "   - Connection limit exceeded (max_connections setting)"
    echo "   - Insufficient database resources (CPU, memory, disk I/O)"
    echo "   - Network timeouts under high load"
    echo "   - Disk space exhaustion"
    echo "   - Lock contention in the database"
fi
echo

echo "🎯 RECOMMENDATIONS FOR NEXT STEPS:"
echo "=================================="
if [ ! -z "\$tps" ] && [ "\$(echo "\$tps < 100" | bc)" = "1" ]; then
    echo "🔧 PERFORMANCE TUNING SUGGESTIONS:"
    echo "   - Review PostgreSQL configuration (shared_buffers, work_mem)"
    echo "   - Analyze slow queries with pg_stat_statements"
    echo "   - Check for missing indexes"
    echo "   - Monitor system resources during load"
fi

if [ \$CLIENTS -lt 50 ]; then
    echo "📈 SCALING TESTING:"
    echo "   - Try higher client counts to find performance limits"
    echo "   - Test with: \$((CLIENTS * 2)), \$((CLIENTS * 5)), \$((CLIENTS * 10)) clients"
fi

echo "🔍 MONITORING RECOMMENDATIONS:"
echo "   - Run performance monitoring during stress tests"
echo "   - Monitor CPU, memory, and disk I/O on database server"
echo "   - Check connection pool usage and limits"
echo "   - Review PostgreSQL logs for errors or warnings"
echo
EOF

# Make scripts executable
RUN chmod +x /opt/scripts/*.sh /opt/scripts/*.py

# Set working directory
WORKDIR /opt/scripts

# Default command
CMD ["/bin/sh"]