VIA_ENABLE = yes
SRC += nuphybar_enhanced.c nuphybar_protocol.c nuphybar_protocol_v3.c nuphybar_ble.c agent_light_transport.c agent_light_control.c agent_light_diagnostics.c
SRC += agent_wire_v3.c

NUPHYBAR_DIAGNOSTICS ?= yes
ifeq ($(NUPHYBAR_DIAGNOSTICS),yes)
CONSOLE_ENABLE = yes
OPT_DEFS += -DNUPHYBAR_DIAGNOSTICS_ENABLE=1
else
CONSOLE_ENABLE = no
OPT_DEFS += -DNUPHYBAR_DIAGNOSTICS_ENABLE=0
endif

ifneq ($(strip $(NUPHYBAR_FIRMWARE_BUILD_ID)),)
OPT_DEFS += -DNUPHYBAR_FIRMWARE_BUILD_ID=$(NUPHYBAR_FIRMWARE_BUILD_ID)
endif
