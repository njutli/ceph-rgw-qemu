#!/bin/bash
set -euo pipefail

# ============================================================
# Test Ceph RGW S3-compatible API with read/write operations
# Creates a temporary test user, runs S3 tests, cleans up.
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

RGW_HOST="172.16.1.101"
RGW_PORT="80"
RGW_ENDPOINT="http://${RGW_HOST}:${RGW_PORT}"
TEST_USER="testuser-$(date +%s)"
TEST_BUCKET="test-bucket-$(date +%s)"
TEST_FILE="/tmp/test-object-$(date +%s).txt"
TEST_CONTENT="Hello from Ceph RGW test at $(date)"
VM1_IP="172.16.1.101"
SSH_PASS="ubuntu"

ssh_vm() {
    sshpass -p "${SSH_PASS}" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 "ubuntu@${VM1_IP}" "$@"
}

echo "========================================"
echo "Ceph RGW S3 API Read/Write Test"
echo "========================================"

# Install awscli if needed
if ! command -v aws &>/dev/null; then
    echo ">>> Installing awscli..."
    sudo apt-get install -y awscli >/dev/null 2>&1
fi

# ============================================================
# Step 1: Create test user on RGW
# ============================================================

echo ""
echo ">>> Step 1: Creating test user..."

USER_JSON=$(ssh_vm "source /etc/profile.d/ceph-proxy.sh 2>/dev/null; sudo radosgw-admin user create --uid=${TEST_USER} --display-name='Test User'" 2>/dev/null)

ACCESS_KEY=$(echo "${USER_JSON}" | grep -o '"access_key": *"[^"]*"' | cut -d'"' -f4)
SECRET_KEY=$(echo "${USER_JSON}" | grep -o '"secret_key": *"[^"]*"' | cut -d'"' -f4)

if [ -z "${ACCESS_KEY:-}" ]; then
    echo "ERROR: Failed to create test user"
    exit 1
fi
echo "User created: ${TEST_USER}"
echo "Access Key: ${ACCESS_KEY}"

# Configure awscli with test user credentials
export AWS_ACCESS_KEY_ID="${ACCESS_KEY}"
export AWS_SECRET_ACCESS_KEY="${SECRET_KEY}"
export AWS_DEFAULT_REGION="us-east-1"

AWS_CMD="aws --endpoint-url=${RGW_ENDPOINT} --no-verify-ssl"

# ============================================================
# Step 2: List buckets (should be empty)
# ============================================================

echo ""
echo ">>> Step 2: List buckets..."
${AWS_CMD} s3 ls 2>&1 || { echo "ERROR: Cannot connect to RGW"; exit 1; }
echo "  Bucket list OK"

# ============================================================
# Step 3: Create bucket
# ============================================================

echo ""
echo ">>> Step 3: Create bucket '${TEST_BUCKET}'..."
${AWS_CMD} s3 mb "s3://${TEST_BUCKET}" 2>&1
echo "  Bucket created"

# ============================================================
# Step 4: Write object
# ============================================================

echo ""
echo ">>> Step 4: Write test object..."
echo "${TEST_CONTENT}" > "${TEST_FILE}"
${AWS_CMD} s3 cp "${TEST_FILE}" "s3://${TEST_BUCKET}/test-object.txt" 2>&1
echo "  Object written: '${TEST_CONTENT}'"

# ============================================================
# Step 5: Read object and verify
# ============================================================

echo ""
echo ">>> Step 5: Read and verify object..."
READ_BACK=$(${AWS_CMD} s3 cp "s3://${TEST_BUCKET}/test-object.txt" - 2>&1)

if [ "${READ_BACK}" = "${TEST_CONTENT}" ]; then
    echo "  PASS: Content matches"
else
    echo "  FAIL: Content mismatch"
    echo "  Expected: ${TEST_CONTENT}"
    echo "  Got:      ${READ_BACK}"
    exit 1
fi

# ============================================================
# Step 6: List objects
# ============================================================

echo ""
echo ">>> Step 6: List objects..."
${AWS_CMD} s3 ls "s3://${TEST_BUCKET}/" 2>&1
echo "  Object listing OK"

# ============================================================
# Step 7: Write multiple objects (batch)
# ============================================================

echo ""
echo ">>> Step 7: Batch write 10 objects..."
for i in $(seq 1 10); do
    echo "batch-object-${i}" > "/tmp/batch-obj-${i}.txt"
    ${AWS_CMD} s3 cp "/tmp/batch-obj-${i}.txt" "s3://${TEST_BUCKET}/batch/batch-obj-${i}.txt" 2>&1 >/dev/null
done
COUNT=$(${AWS_CMD} s3 ls "s3://${TEST_BUCKET}/batch/" 2>&1 | wc -l)
echo "  ${COUNT} objects written"
if [ "${COUNT}" -ne 10 ]; then
    echo "  FAIL: Expected 10 objects, got ${COUNT}"
    exit 1
fi
echo "  PASS: Batch write verified"

# ============================================================
# Step 8: Delete test data
# ============================================================

echo ""
echo ">>> Step 8: Cleaning up test data..."

echo "  Deleting objects..."
${AWS_CMD} s3 rm "s3://${TEST_BUCKET}" --recursive 2>&1 >/dev/null

echo "  Deleting bucket..."
${AWS_CMD} s3 rb "s3://${TEST_BUCKET}" --force 2>&1 >/dev/null
echo "  Bucket '${TEST_BUCKET}' deleted"

# Verify bucket is gone
if ${AWS_CMD} s3 ls "s3://${TEST_BUCKET}" 2>&1 >/dev/null; then
    echo "  WARNING: Bucket still exists"
else
    echo "  Bucket deletion verified"
fi

# ============================================================
# Step 9: Delete test user
# ============================================================

echo ""
echo ">>> Step 9: Deleting test user..."

ssh_vm "source /etc/profile.d/ceph-proxy.sh 2>/dev/null; sudo radosgw-admin user remove --uid=${TEST_USER} --purge-data" 2>/dev/null || true

# Verify user is removed
if ssh_vm "source /etc/profile.d/ceph-proxy.sh 2>/dev/null; sudo radosgw-admin user info --uid=${TEST_USER}" 2>/dev/null >/dev/null; then
    echo "  WARNING: User still exists"
else
    echo "  User '${TEST_USER}' removed"
fi

# ============================================================
# Clean up temp files
# ============================================================

rm -f "${TEST_FILE}" /tmp/batch-obj-*.txt 2>/dev/null || true

unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION

echo ""
echo "========================================"
echo "All tests PASSED"
echo "========================================"
