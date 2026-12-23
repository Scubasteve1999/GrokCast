import Foundation

/// Canonical single source of truth for weather conditions based on WMO codes.
/// Handles mapping, day/night symbols, display text, precip labels, and background/mood categorization.
/// Night bias for tints is encapsulated here.
/// Replaces all duplicated WMO switch blocks across WeatherBackgroundView,
/// ForecastView, NWSService, OpenMeteo* etc.
/// Backward-compatible via thin wrapper functions below (existing call sites unchanged).
enum WeatherCondition: Equatable {
  case clear
  case mainlyClear
  case overcast
  case fog
  case drizzle
  case rain
  case freezingRain
  case sleet
  case snow
  case snowGrains
  case rainShowers
  case snowShowers
  case thunderstorm
  case unknown

  /// Clean canonical initializer from WMO code (primary entry point).
  init(fromWMO code: Int) {
    switch code {
    case 0:
      self = .clear
    case 1, 2:
      self = .mainlyClear
    case 3:
      self = .overcast
    case 45, 48:
      self = .fog
    case 51, 53, 55:
      self = .drizzle
    case 61, 63, 65:
      self = .rain
    case 56, 57, 66, 67:
      self = .freezingRain
    case 68, 69, 79:
      self = .sleet
    case 71, 73, 75:
      self = .snow
    case 77:
      self = .snowGrains
    case 80, 81, 82:
      self = .rainShowers
    case 85, 86:
      self = .snowShowers
    case 95, 96, 99:
      self = .thunderstorm
    default:
      self = .unknown
    }
  }

  /// Symbol name (SF Symbol), with day/night awareness moved into the type.
  func symbolName(isDay: Bool = true) -> String {
    switch self {
    case .clear:
      return isDay ? "sun.max.fill" : "moon.stars.fill"
    case .mainlyClear:
      return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
    case .overcast:
      return "cloud.fill"
    case .fog:
      return "cloud.fog.fill"
    case .drizzle:
      return "cloud.drizzle.fill"
    case .rain:
      return "cloud.rain.fill"
    case .freezingRain, .sleet:
      return "cloud.sleet.fill"
    case .snow, .snowGrains, .snowShowers:
      return "cloud.snow.fill"
    case .rainShowers:
      return "cloud.heavyrain.fill"
    case .thunderstorm:
      return "cloud.bolt.rain.fill"
    case .unknown:
      return isDay ? "cloud.sun.fill" : "moon.stars.fill"
    }
  }

  /// Human display text (e.g. for conditionText). NWS shortForecast may override at call site.
  var displayText: String {
    switch self {
    case .clear: return "Clear"
    case .mainlyClear: return "Mainly Clear"
    case .overcast: return "Overcast"
    case .fog: return "Fog"
    case .drizzle: return "Drizzle"
    case .rain: return "Rain"
    case .freezingRain: return "Freezing Rain"
    case .sleet: return "Sleet"
    case .snow: return "Snow"
    case .snowGrains: return "Snow Grains"
    case .rainShowers: return "Rain Showers"
    case .snowShowers: return "Snow Showers"
    case .thunderstorm: return "Thunderstorm"
    case .unknown: return "Variable"
    }
  }

  /// Falling precip / convective, not just cloudy. Used to reconcile Now vs HRRR rain-now.
  var isPrecipitating: Bool {
    switch self {
    case .drizzle, .rain, .freezingRain, .sleet, .snow, .snowGrains, .rainShowers, .snowShowers,
      .thunderstorm:
      return true
    case .clear, .mainlyClear, .overcast, .fog, .unknown:
      return false
    }
  }

  /// Short precip type label for UI (e.g. "45% Rain" in Forecast rows). Centralizes the old shortPrecipType.
  var shortPrecipType: String {
    switch self {
    case .drizzle, .rain, .rainShowers: return "Rain"
    case .freezingRain: return "Freezing Rain"
    case .sleet: return "Sleet"
    case .snow, .snowGrains, .snowShowers: return "Snow"
    case .thunderstorm: return "T-Storm"
    default: return "Precip"
    }
  }

  /// Forecast row label aligned with precip chance (avoids "0% T-Storm" when probability is nil/zero).
  func rowPrecipTypeLabel(precipChance: Int) -> String {
    precipChance >= 15 ? shortPrecipType : "Precip"
  }

  /// Forecast row icon aligned with precip chance (don't show storm/rain icons at 0% precip).
  func rowSymbolName(precipChance: Int, isDay: Bool = true) -> String {
    guard precipChance >= 15 else {
      switch self {
      case .thunderstorm, .rain, .rainShowers, .drizzle, .freezingRain, .sleet, .snow, .snowGrains,
        .snowShowers:
        return WeatherCondition.mainlyClear.symbolName(isDay: isDay)
      default:
        return symbolName(isDay: isDay)
      }
    }
    return symbolName(isDay: isDay)
  }

  // MARK: - Background categorization (for WeatherBackgroundView)
  // Single source; eliminates duplicated WMO case lists.

  enum BackgroundCategory {
    case clear
    case partlyCloudy
    case overcast
    case fog
    case rain
    case sleet
    case snow
    case thunderstorm
    case neutral
  }

  var backgroundCategory: BackgroundCategory {
    switch self {
    case .clear: return .clear
    case .mainlyClear: return .partlyCloudy
    case .overcast: return .overcast
    case .fog: return .fog
    case .drizzle, .rain, .rainShowers: return .rain
    case .freezingRain, .sleet: return .sleet
    case .snow, .snowGrains, .snowShowers: return .snow
    case .thunderstorm: return .thunderstorm
    case .unknown: return .neutral
    }
  }

  // MARK: - Dynamic mood category + tints (night bias moved here)

  enum MoodCategory {
    case clear
    case partlyCloudyOvercastFog
    case rain
    case thunderstorm
    case neutral
  }

  var moodCategory: MoodCategory {
    switch backgroundCategory {
    case .clear:
      return .clear
    case .partlyCloudy, .overcast, .fog:
      return .partlyCloudyOvercastFog
    case .rain, .sleet:
      return .rain
    case .snow:
      return .neutral
    case .thunderstorm:
      return .thunderstorm
    case .neutral:
      return .neutral
    }
  }

  /// Returns the exact hex for mood tint (night bias encapsulated; view does Color(hex:)).
  func moodTintHex(isDay: Bool) -> String {
    let cat = moodCategory
    if !isDay {
      // Night: cooler moodier bias across all (even clear).
      switch cat {
      case .clear: return "#0B0E16"
      case .partlyCloudyOvercastFog: return "#0C0F15"
      case .rain: return "#08101A"
      case .thunderstorm: return "#0D0A17"
      case .neutral: return "#0B0E14"
      }
    } else {
      switch cat {
      case .clear: return "#1C160E"
      case .partlyCloudyOvercastFog: return "#0E1015"
      case .rain: return "#0A111B"
      case .thunderstorm: return "#110C1B"
      case .neutral: return "#0F0F0F"
      }
    }
  }

  /// Mood overlay opacity. Night bias + per-cat values.
  func moodOpacity(isNight: Bool) -> Double {
    if isNight { return 0.18 }
    switch moodCategory {
    case .clear: return 0.12
    case .partlyCloudyOvercastFog: return 0.10
    case .rain: return 0.15
    case .thunderstorm: return 0.17
    case .neutral: return 0.10
    }
  }
}

// MARK: - Backward compatibility thin wrappers (delegating to canonical type)

/// WMO code -> (SF Symbol name, display text). Delegates to WeatherCondition (single source).
func mapWeatherCode(_ code: Int, isDay: Bool = true) -> (symbol: String, text: String) {
  let cond = WeatherCondition(fromWMO: code)
  return (cond.symbolName(isDay: isDay), cond.displayText)
}
