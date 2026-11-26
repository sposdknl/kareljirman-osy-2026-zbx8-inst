IMAGE_NAME = "bento/debian-13"

Vagrant.configure("2") do |config|
    config.ssh.insert_key = false

    config.vm.provider "virtualbox" do |v|
        v.name   = "jirmank-zbx8-debian13"
        v.memory = 2048
        v.cpus   = 2
    end

    config.vm.define "debian" do |debian|
        debian.vm.box = IMAGE_NAME
        # Hostname "zbx8-debian13" nastavuje install-zabbix-server.sh (hostnamectl).
        # debian.vm.hostname u boxu bento/debian-13 restartoval sit a shodil SSH.

        # Web Zabbixu: http://127.0.0.1:8080/zabbix/ (jen z hostitele)
        debian.vm.network "forwarded_port", guest: 80, host: 8080, host_ip: "127.0.0.1"
        # SSH jen na loopbacku hostitele (pouziva ho i vagrant ssh)
        debian.vm.network "forwarded_port", guest: 22, host: 2206, host_ip: "127.0.0.1", id: "ssh"
    end

    # Export hosta sposdk.cz se nahraje do VM (nezavisle na sdilene slozce /vagrant)
    config.vm.provision "file", source: "Zabbix/export/sposdk.cz_hosts.yaml",
                                destination: "/tmp/sposdk.cz_hosts.yaml"

    # 1) Repozitar Zabbix 8.0, MariaDB, Zabbix server, frontend, Apache, Agent 2
    config.vm.provision "shell", path: "scripts/install-zabbix-server.sh"

    # 2) Pres Zabbix API: lokalni host, import sposdk.cz, zmena hesla Admin
    config.vm.provision "shell", path: "scripts/configure-zabbix-hosts.sh"
end
