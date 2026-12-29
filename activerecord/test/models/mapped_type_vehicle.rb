# frozen_string_literal: true

class MappedTypeVehicle < ActiveRecord::Base
  inheritance_types "MappedTypeVehicle" => 1, "MappedTypeVehicle::Car" => 2, "MappedTypeVehicle::Truck" => 3

  class Car < MappedTypeVehicle; end
  class Truck < MappedTypeVehicle; end
  class Bike < MappedTypeVehicle; end
end
