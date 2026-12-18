[group("x")]
status:
    vexctl status

ssh target:
    ssh-copy-id {{target}}

rollback:
    sudo vexctl rollback

extra:
    true
