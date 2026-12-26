VM := bash vm.sh

.DEFAULT_GOAL := up
.PHONY: up stop restart status key destroy forget

up:
	@$(VM) up

stop:
	@$(VM) stop

restart:
	@$(VM) stop
	@$(VM) up

status:
	@$(VM) status

key:
	@$(VM) key

destroy:
	@$(VM) destroy

forget:
	@$(VM) forget
