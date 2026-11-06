# -*- mode: ruby -*-
# vi: set ft=ruby :

ENV_FILE = File.join(__dir__, ".env")
abort "Vagrantfile: .env nao encontrado. Rode: cp .env.example .env" unless File.exist?(ENV_FILE)
LAB_ENV = File.readlines(ENV_FILE).filter_map { |line|
  m = line.match(/^\s*([A-Za-z_]\w*)=(?:"(.*)"|'(.*)'|(\S*))\s*$/)
  [m[1], m[2] || m[3] || m[4]] if m
}.to_h

def lab_env(key)
  LAB_ENV.fetch(key) { abort "Vagrantfile: #{key} nao definido no .env" }
end

VMS = {
  "ad"         => { ip: lab_env("IP_AD"), memory: 2048, cpus: 2, fqdn: "ad.empresa.local",
                    forwards: [{ guest: 80, host: 8081 }] },
  "manager"    => { ip: lab_env("IP_MANAGER"), memory: 2048, cpus: 2 },
  "zero-trust" => { ip: lab_env("IP_ZERO_TRUST"), memory: 3072, cpus: 4,
                    forwards: [{ guest: 80, host: 8082 }] },
  "teste"      => { ip: lab_env("IP_TESTE"), memory: 2048, cpus: 2 },
}

GUI = %w[1 true yes on].include?(ENV.fetch("VAGRANT_GUI", "").strip.downcase)

HOSTS_FILE = ([
  "127.0.0.1   localhost",
  "::1         localhost ip6-localhost ip6-loopback",
] + VMS.map { |name, cfg|
  names = [cfg[:fqdn], name].compact.join(" ")
  "#{cfg[:ip].ljust(15)} #{names}"
}).join("\n")

Vagrant.configure("2") do |config|
  config.vm.box = "bento/ubuntu-26.04"
  config.vm.box_check_update = true
  config.ssh.insert_key = false

  # vbguest 0.32 nao funciona no Ruby 3.3
  if Vagrant.has_plugin?("vagrant-vbguest")
    config.vbguest.auto_update = false
  end

  config.vm.provision "base", type: "shell",
    env: { "VM_SUPORTE_PASS" => lab_env("VM_SUPORTE_PASS") },
    inline: <<-SHELL
    set -eux

    if ! id -u suporte >/dev/null 2>&1; then
      useradd -m -s /bin/bash -G sudo suporte
    fi
    set +x
    echo "suporte:$VM_SUPORTE_PASS" | chpasswd
    set -x

    mkdir -p /etc/ssh/sshd_config.d
    cat > /etc/ssh/sshd_config.d/00-lab-ssh.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
EOF
    chmod 644 /etc/ssh/sshd_config.d/00-lab-ssh.conf
    /usr/sbin/sshd -t
    systemctl restart ssh 2>/dev/null || systemctl restart sshd

    echo '%sudo ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/90-sudo-nopasswd
    chmod 440 /etc/sudoers.d/90-sudo-nopasswd
  SHELL

  config.vm.provision "hosts", type: "shell", inline: <<-SHELL
    cat > /etc/hosts <<'EOF'
#{HOSTS_FILE}
EOF
    echo "127.0.1.1 $(hostname)" >> /etc/hosts
  SHELL

  VMS.each do |vm_name, cfg|
    config.vm.define vm_name do |vm_config|
      vm_config.vm.hostname = vm_name
      vm_config.vm.network "private_network",
        ip: cfg[:ip],
        virtualbox__intnet: "empresa-zt"

      (cfg[:forwards] || []).each do |fw|
        vm_config.vm.network "forwarded_port",
          guest: fw[:guest],
          host: fw[:host],
          host_ip: "127.0.0.1",
          id: "#{vm_name}-#{fw[:guest]}"
      end

      vm_config.vm.provider "virtualbox" do |vb|
        vb.name = vm_name
        vb.gui = GUI
        vb.memory = cfg[:memory]
        vb.cpus = cfg[:cpus]
        vb.customize ["modifyvm", :id, "--ioapic", "on"]
      end

      provision_script = File.join(__dir__, "scripts", "provision-#{vm_name}.sh")
      if File.exist?(provision_script)
        vm_config.vm.provision "provision", type: "shell",
          privileged: true,
          inline: "/vagrant/scripts/provision-#{vm_name}.sh"
      end
    end
  end
end
