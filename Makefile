# 80/443 web, 3478 STUN/TURN, 5222/5223 clients, 5269 other servers,
# 5443 administration
WEBMIN_FW_TCP_INCOMING = 22 80 443 3478 5222 5223 5269 5443 12320 12321
WEBMIN_FW_UDP_INCOMING = 3478
WEBMIN_FW_TCP_INCOMING_REJECT = 4369

COMMON_OVERLAYS = nginx

include $(FAB_PATH)/common/mk/turnkey/mysql.mk
include $(FAB_PATH)/common/mk/turnkey.mk
