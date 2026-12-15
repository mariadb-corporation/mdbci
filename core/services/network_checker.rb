# frozen_string_literal: true

require 'yaml'

require_relative 'log_storage'
require_relative 'machine_configurator'
require_relative '../models/result'

# This class checks the health of network resources
module NetworkChecker
  NETWORK_RESOURCES_FILE_NAME = 'required-network-resources.yaml'
  DNS_CONFIG_PATH = '/etc/systemd/resolved.conf.d/10-vagrant-host.conf'
  HOST_IP_COMMAND = 'ip -4 route show default | cut -d" " -f3'
  
  # Check all resources for availability
  # @return [Result::Base] success if all resources available
  def self.resources_available?(machine_configurator, machine, logger)
    resources = load_resources
    return Result.ok(machine) if resources.nil?

    tool = if check_available_tool?('curl', machine_configurator, machine, logger)
             :curl
           else
             :wget
           end
    availability_table = resources.each_with_object({}) do |resource, table|
      table[resource] = check_resource?(tool, machine_configurator, machine, resource, logger)
    end
    print_table(availability_table, logger)
    unless test_result(availability_table)
      return Result.error('Network resources are not available.')
    end

    logger.debug('Network resources are available.')
    Result.ok(machine)
  end
  
  # Configures DNS=host_ip and DNSSEC=no on the target virtual machine
  # @return [Result::Base]
  def self.configure_dns?(machine_configurator, machine, logger)
    ip_result = fetch_host_ip(machine_configurator, machine, logger)
    return ip_result unless ip_result.respond_to?(:success?) ? ip_result.success? : !ip_result.error?

    ip = ip_result.value.to_s.strip
    return Result.error('Default route returned an empty host IP.') if ip.empty?

    conf_dir  = "/etc/systemd/resolved.conf.d"
    conf_path = "#{conf_dir}/10-vagrant-host.conf"

    cmd = [
      "sudo install -d -m 0755 #{conf_dir}",
      "printf %s\\\\n [Resolve] DNS=#{ip} DNSSEC=no | sudo tee #{conf_path} >/dev/null",
      "sudo chmod 0644 #{conf_path}",
      "sudo systemctl restart systemd-resolved"
    ].join(" && ")


    logger.debug("Configuring DNS on target machine with DNS=#{ip} and DNSSEC=no")
    result = machine_configurator.run_command(machine, cmd, logger)
    unless result.success?
      return Result.error("Failed to configure DNS on target machine: #{result.value}")
    end

    logger.debug('DNS configuration completed.')
    Result.ok(machine)
  end

  # @return [Result::Base]
  def self.fetch_host_ip(machine_configurator, machine, logger)
    logger.debug('Fetching host IP from target machine default route')
    result = machine_configurator.run_command(machine, HOST_IP_COMMAND, logger)
    return Result.error("Failed to determine host IP: #{result.value}") unless result.success?

    ip = result.value.to_s.lines.first.to_s.strip
    return Result.error('Default route returned an empty host IP.') if ip.empty?

    Result.ok(ip)
  end

  # Load network resources from the user's configuration file if the file is available
  # Load default network resources if the file is not available
  # @return [Array<String>] resources read from the file
  def self.load_resources
    YAML.safe_load(File.read(ConfigurationReader.path_to_file(NETWORK_RESOURCES_FILE_NAME)))
  end

  def self.check_resource?(tool, machine_configurator, machine, resource, logger)
    case tool
    when :curl
      check_resource_by_curl?(machine_configurator, machine, resource, logger)
    else
      check_resource_by_wget?(machine_configurator, machine, resource, logger)
    end
  end

  # Check single resource for availability by curl
  # @return [Boolean] true if resource available
  def self.check_resource_by_curl?(machine_configurator, machine, resource, logger)
    result = machine_configurator.run_command(machine, "curl -Is #{resource} | head -n 1", logger)
    curl_responce_successfull?(result.value)
  end

  # Check single resource for availability by wget
  #  @return [Boolean] true if resource available
  def self.check_resource_by_wget?(machine_configurator, machine, resource, logger)
    result = machine_configurator.run_command(machine, "wget -S -q --spider #{resource}", logger)
    result.success?
  end

  # Checks the string from curl for correctness
  # The correct string is 2xx, 3xx, 4xx
  def self.curl_responce_successfull?(curl_info)
    curl_info =~ /[234][0-9][0-9]/
  end

  # Checks the tool for availability
  # @return [Boolean] true if tool available
  def self.check_available_tool?(tool, machine_configurator, machine, logger)
    result = machine_configurator.run_command(machine, "#{tool} -V", logger)
    if result.success?
      logger.debug "#{tool} is available"
      return true
    end
    logger.debug("#{tool} is not available")
    false
  end

  def self.print_table(table, logger)
    logger.debug('Network resource availability check:')
    table.each do |resource, result_string|
      if result_string
        logger.debug("#{resource}: Ok")
      else
        logger.debug("#{resource}: Error")
      end
    end
  end

  # @return [Boolean] false if one of the results failed
  def self.test_result(table)
    table.all? do |_resource, result_string|
      result_string
    end
  end
end
