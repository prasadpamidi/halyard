import Foundation

/// One made-up week of water in the sixteen layouts servers were seen to
/// use, or plausibly could. Every one says the same: 14,700 ml in all,
/// most on the 20th, least on the 19th. In layout 09 the 17th is missing.
enum WeekLayouts {
    static let all: [(name: String, text: String)] = [
        ("01 flat rows", #"""
        [{"date": "2026-12-14", "total_ml": 2100}, {"date": "2026-12-15", "total_ml": 1750}, {"date": "2026-12-16", "total_ml": 2600}, {"date": "2026-12-17", "total_ml": 1900}, {"date": "2026-12-18", "total_ml": 2300}, {"date": "2026-12-19", "total_ml": 1200}, {"date": "2026-12-20", "total_ml": 2850}]
        """#),
        ("02 envelope", #"""
        {"capability": "x", "result": {"days": [{"date": "2026-12-14", "total_ml": 2100}, {"date": "2026-12-15", "total_ml": 1750}, {"date": "2026-12-16", "total_ml": 2600}, {"date": "2026-12-17", "total_ml": 1900}, {"date": "2026-12-18", "total_ml": 2300}, {"date": "2026-12-19", "total_ml": 1200}, {"date": "2026-12-20", "total_ml": 2850}]}}
        """#),
        ("03 value nested in each day", #"""
        {"result": {"days": [{"date": "2026-12-14", "hydration": {"total_ml": 2100, "goal_ml": 3000}}, {"date": "2026-12-15", "hydration": {"total_ml": 1750, "goal_ml": 3000}}, {"date": "2026-12-16", "hydration": {"total_ml": 2600, "goal_ml": 3000}}, {"date": "2026-12-17", "hydration": {"total_ml": 1900, "goal_ml": 3000}}, {"date": "2026-12-18", "hydration": {"total_ml": 2300, "goal_ml": 3000}}, {"date": "2026-12-19", "hydration": {"total_ml": 1200, "goal_ml": 3000}}, {"date": "2026-12-20", "hydration": {"total_ml": 2850, "goal_ml": 3000}}]}}
        """#),
        ("04 object keyed by date", #"""
        {"result": {"2026-12-14": {"total_ml": 2100}, "2026-12-15": {"total_ml": 1750}, "2026-12-16": {"total_ml": 2600}, "2026-12-17": {"total_ml": 1900}, "2026-12-18": {"total_ml": 2300}, "2026-12-19": {"total_ml": 1200}, "2026-12-20": {"total_ml": 2850}}}
        """#),
        ("05 date:number map", #"""
        {"result": {"hydration_ml": {"2026-12-14": 2100, "2026-12-15": 1750, "2026-12-16": 2600, "2026-12-17": 1900, "2026-12-18": 2300, "2026-12-19": 1200, "2026-12-20": 2850}}}
        """#),
        ("06 parallel lists", #"""
        {"result": {"dates": ["2026-12-14", "2026-12-15", "2026-12-16", "2026-12-17", "2026-12-18", "2026-12-19", "2026-12-20"], "total_ml": [2100, 1750, 2600, 1900, 2300, 1200, 2850]}}
        """#),
        ("07 numbers as text", #"""
        [{"date": "2026-12-14", "total_ml": "2100"}, {"date": "2026-12-15", "total_ml": "1750"}, {"date": "2026-12-16", "total_ml": "2600"}, {"date": "2026-12-17", "total_ml": "1900"}, {"date": "2026-12-18", "total_ml": "2300"}, {"date": "2026-12-19", "total_ml": "1200"}, {"date": "2026-12-20", "total_ml": "2850"}]
        """#),
        ("08 numbers with unit", #"""
        [{"date": "2026-12-14", "water": "2100 ml"}, {"date": "2026-12-15", "water": "1750 ml"}, {"date": "2026-12-16", "water": "2600 ml"}, {"date": "2026-12-17", "water": "1900 ml"}, {"date": "2026-12-18", "water": "2300 ml"}, {"date": "2026-12-19", "water": "1200 ml"}, {"date": "2026-12-20", "water": "2850 ml"}]
        """#),
        ("09 one missing day", #"""
        [{"date": "2026-12-14", "total_ml": 2100}, {"date": "2026-12-15", "total_ml": 1750}, {"date": "2026-12-16", "total_ml": 2600}, {"date": "2026-12-17", "total_ml": null}, {"date": "2026-12-18", "total_ml": 2300}, {"date": "2026-12-19", "total_ml": 1200}, {"date": "2026-12-20", "total_ml": 2850}]
        """#),
        ("10 sentence before JSON", #"""
        Here is the hydration history:
        [{"date": "2026-12-14", "total_ml": 2100}, {"date": "2026-12-15", "total_ml": 1750}, {"date": "2026-12-16", "total_ml": 2600}, {"date": "2026-12-17", "total_ml": 1900}, {"date": "2026-12-18", "total_ml": 2300}, {"date": "2026-12-19", "total_ml": 1200}, {"date": "2026-12-20", "total_ml": 2850}]
        """#),
        ("11 beside another table", #"""
        {"result": {"known_facts": {"facts": [{"fact_key": "meal:example_0", "value": "Example preference text", "category": "constraint", "domain": "meal", "confidence": 0.8}, {"fact_key": "meal:example_1", "value": "Example preference text", "category": "pattern", "domain": "meal", "confidence": 0.9}, {"fact_key": "meal:example_2", "value": "Example preference text", "category": "constraint", "domain": "meal", "confidence": 0.8}, {"fact_key": "meal:example_3", "value": "Example preference text", "category": "pattern", "domain": "meal", "confidence": 0.9}, {"fact_key": "meal:example_4", "value": "Example preference text", "category": "constraint", "domain": "meal", "confidence": 0.8}, {"fact_key": "meal:example_5", "value": "Example preference text", "category": "pattern", "domain": "meal", "confidence": 0.9}, {"fact_key": "meal:example_6", "value": "Example preference text", "category": "constraint", "domain": "meal", "confidence": 0.8}, {"fact_key": "meal:example_7", "value": "Example preference text", "category": "pattern", "domain": "meal", "confidence": 0.9}, {"fact_key": "meal:example_8", "value": "Example preference text", "category": "constraint", "domain": "meal", "confidence": 0.8}, {"fact_key": "meal:example_9", "value": "Example preference text", "category": "pattern", "domain": "meal", "confidence": 0.9}]}, "hydration": {"days": [{"date": "2026-12-14", "total_ml": 2100}, {"date": "2026-12-15", "total_ml": 1750}, {"date": "2026-12-16", "total_ml": 2600}, {"date": "2026-12-17", "total_ml": 1900}, {"date": "2026-12-18", "total_ml": 2300}, {"date": "2026-12-19", "total_ml": 1200}, {"date": "2026-12-20", "total_ml": 2850}]}}}
        """#),
        ("12 beside a shallower table", #"""
        {"result": {"alerts": [{"code": 1, "level": 1}, {"code": 2, "level": 2}, {"code": 3, "level": 3}], "hydration": {"days": [{"date": "2026-12-14", "total_ml": 2100}, {"date": "2026-12-15", "total_ml": 1750}, {"date": "2026-12-16", "total_ml": 2600}, {"date": "2026-12-17", "total_ml": 1900}, {"date": "2026-12-18", "total_ml": 2300}, {"date": "2026-12-19", "total_ml": 1200}, {"date": "2026-12-20", "total_ml": 2850}]}}}
        """#),
        ("13 one level deeper", #"""
        {"result": {"data": {"hydration": {"week": {"days": [{"date": "2026-12-14", "total_ml": 2100}, {"date": "2026-12-15", "total_ml": 1750}, {"date": "2026-12-16", "total_ml": 2600}, {"date": "2026-12-17", "total_ml": 1900}, {"date": "2026-12-18", "total_ml": 2300}, {"date": "2026-12-19", "total_ml": 1200}, {"date": "2026-12-20", "total_ml": 2850}]}}}}}
        """#),
        ("14 drinks listed per day", #"""
        {"result": {"days": [{"date": "2026-12-14", "logs": [{"time": "09:00", "ml": 1050}, {"time": "15:00", "ml": 1050}]}, {"date": "2026-12-15", "logs": [{"time": "09:00", "ml": 875}, {"time": "15:00", "ml": 875}]}, {"date": "2026-12-16", "logs": [{"time": "09:00", "ml": 1300}, {"time": "15:00", "ml": 1300}]}, {"date": "2026-12-17", "logs": [{"time": "09:00", "ml": 950}, {"time": "15:00", "ml": 950}]}, {"date": "2026-12-18", "logs": [{"time": "09:00", "ml": 1150}, {"time": "15:00", "ml": 1150}]}, {"date": "2026-12-19", "logs": [{"time": "09:00", "ml": 600}, {"time": "15:00", "ml": 600}]}, {"date": "2026-12-20", "logs": [{"time": "09:00", "ml": 1425}, {"time": "15:00", "ml": 1425}]}]}}
        """#),
        ("15 several metrics as rows", #"""
        [{"date": "2026-12-14", "metric": "water_ml", "value": 2100}, {"date": "2026-12-14", "metric": "steps", "value": 8000}, {"date": "2026-12-15", "metric": "water_ml", "value": 1750}, {"date": "2026-12-15", "metric": "steps", "value": 8000}, {"date": "2026-12-16", "metric": "water_ml", "value": 2600}, {"date": "2026-12-16", "metric": "steps", "value": 8000}, {"date": "2026-12-17", "metric": "water_ml", "value": 1900}, {"date": "2026-12-17", "metric": "steps", "value": 8000}, {"date": "2026-12-18", "metric": "water_ml", "value": 2300}, {"date": "2026-12-18", "metric": "steps", "value": 8000}, {"date": "2026-12-19", "metric": "water_ml", "value": 1200}, {"date": "2026-12-19", "metric": "steps", "value": 8000}, {"date": "2026-12-20", "metric": "water_ml", "value": 2850}, {"date": "2026-12-20", "metric": "steps", "value": 8000}]
        """#),
        ("16 one JSON block per day", #"""
        {"date": "2026-12-14", "total_ml": 2100}
        {"date": "2026-12-15", "total_ml": 1750}
        {"date": "2026-12-16", "total_ml": 2600}
        {"date": "2026-12-17", "total_ml": 1900}
        {"date": "2026-12-18", "total_ml": 2300}
        {"date": "2026-12-19", "total_ml": 1200}
        {"date": "2026-12-20", "total_ml": 2850}
        """#),
    ]
}
