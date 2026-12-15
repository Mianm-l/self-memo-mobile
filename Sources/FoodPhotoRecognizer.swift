import Foundation
import ImageIO
import UIKit
import Vision

/// 常见食物与宠物食材热量参考条目（用于纯本地离线识图与快速替换候选）
struct FoodCalorieReferenceEntry: Identifiable, Hashable {
    let id: String
    let name: String
    let category: FoodCategory
    let kcalPer100g: Double
    let proteinPct: Double
    let fatPct: Double
    let carbPct: Double
    let defaultServingGrams: Double
    let keywords: [String]
    let visionTokens: [String]
    let safetyWarning: String?
}

enum FoodCalorieReferenceCatalog {
    static let entries: [FoodCalorieReferenceEntry] = [
        // 肉类与禽蛋（单一原料）
        FoodCalorieReferenceEntry(
            id: "chicken-breast",
            name: "水煮鸡胸肉",
            category: .single,
            kcalPer100g: 133,
            proteinPct: 24.6,
            fatPct: 3.1,
            carbPct: 0,
            defaultServingGrams: 40,
            keywords: ["鸡胸", "鸡肉", "白斩鸡", "鸡丝", "鸡肉丝"],
            visionTokens: ["chicken", "poultry", "turkey", "chicken_breast", "meat", "white_meat"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "chicken-thigh",
            name: "去皮鸡腿肉（熟）",
            category: .single,
            kcalPer100g: 175,
            proteinPct: 21.5,
            fatPct: 9.2,
            carbPct: 0,
            defaultServingGrams: 40,
            keywords: ["鸡腿", "鸡腿肉", "琵琶腿"],
            visionTokens: ["drumstick", "chicken_leg", "roast_chicken", "fried_chicken"],
            safetyWarning: "若为人类调味/油炸鸡腿，请剔除骨头、鸡皮与调料后再喂"
        ),
        FoodCalorieReferenceEntry(
            id: "duck-breast",
            name: "水煮鸭胸肉",
            category: .single,
            kcalPer100g: 155,
            proteinPct: 22.0,
            fatPct: 6.5,
            carbPct: 0,
            defaultServingGrams: 40,
            keywords: ["鸭胸", "鸭肉"],
            visionTokens: ["duck"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "lean-beef",
            name: "水煮瘦牛肉",
            category: .single,
            kcalPer100g: 150,
            proteinPct: 26.0,
            fatPct: 4.5,
            carbPct: 0,
            defaultServingGrams: 45,
            keywords: ["牛肉", "牛腱", "牛里脊", "牛排", "肥牛"],
            visionTokens: ["beef", "steak", "red_meat", "roast_beef", "veal"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "lean-pork",
            name: "水煮瘦猪肉",
            category: .single,
            kcalPer100g: 143,
            proteinPct: 20.3,
            fatPct: 6.2,
            carbPct: 0,
            defaultServingGrams: 40,
            keywords: ["猪肉", "猪里脊", "瘦肉"],
            visionTokens: ["pork", "ham", "bacon"],
            safetyWarning: "培根/火腿类高盐加工肉不建议给宠物多食"
        ),
        FoodCalorieReferenceEntry(
            id: "lamb-meat",
            name: "熟瘦羊肉",
            category: .single,
            kcalPer100g: 198,
            proteinPct: 20.5,
            fatPct: 12.2,
            carbPct: 0,
            defaultServingGrams: 40,
            keywords: ["羊肉", "羊排", "羊腿"],
            visionTokens: ["lamb", "mutton"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "chicken-liver",
            name: "熟鸡肝",
            category: .single,
            kcalPer100g: 167,
            proteinPct: 24.5,
            fatPct: 6.5,
            carbPct: 1.1,
            defaultServingGrams: 15,
            keywords: ["鸡肝", "鸭肝", "猪肝", "动物肝脏"],
            visionTokens: ["liver", "offal"],
            safetyWarning: "肝脏富含维生素 A，建议单次少量喂食"
        ),
        FoodCalorieReferenceEntry(
            id: "salmon",
            name: "水煮三文鱼",
            category: .single,
            kcalPer100g: 206,
            proteinPct: 22.1,
            fatPct: 12.4,
            carbPct: 0,
            defaultServingGrams: 30,
            keywords: ["三文鱼", "鲑鱼"],
            visionTokens: ["salmon", "sashimi", "fillet"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "basa-fish",
            name: "水煮巴沙鱼 / 鳕鱼",
            category: .single,
            kcalPer100g: 91,
            proteinPct: 18.5,
            fatPct: 1.5,
            carbPct: 0,
            defaultServingGrams: 50,
            keywords: ["巴沙鱼", "龙利鱼", "鳕鱼", "鱼肉", "鱼柳"],
            visionTokens: ["fish", "seafood", "cod", "whitefish", "tuna", "mackerel"],
            safetyWarning: "注意剔净鱼刺"
        ),
        FoodCalorieReferenceEntry(
            id: "shrimp",
            name: "水煮虾仁",
            category: .single,
            kcalPer100g: 99,
            proteinPct: 20.9,
            fatPct: 0.9,
            carbPct: 0.2,
            defaultServingGrams: 25,
            keywords: ["虾仁", "大虾", "基围虾", "明虾"],
            visionTokens: ["shrimp", "prawn", "shellfish", "crab"],
            safetyWarning: "需去壳去头尾，确认宠物无甲壳类过敏"
        ),
        FoodCalorieReferenceEntry(
            id: "egg-yolk",
            name: "熟蛋黄",
            category: .single,
            kcalPer100g: 328,
            proteinPct: 15.2,
            fatPct: 28.2,
            carbPct: 3.4,
            defaultServingGrams: 18,
            keywords: ["蛋黄", "鸡蛋黄", "鹌鹑蛋黄"],
            visionTokens: ["egg_yolk", "yolk"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "whole-egg",
            name: "水煮全蛋",
            category: .single,
            kcalPer100g: 144,
            proteinPct: 12.6,
            fatPct: 9.5,
            carbPct: 1.1,
            defaultServingGrams: 50,
            keywords: ["鸡蛋", "水煮蛋", "全蛋", "鹌鹑蛋"],
            visionTokens: ["egg", "boiled_egg", "fried_egg", "omelet"],
            safetyWarning: nil
        ),

        // 蔬果与薯类主食
        FoodCalorieReferenceEntry(
            id: "steamed-pumpkin",
            name: "蒸南瓜",
            category: .single,
            kcalPer100g: 26,
            proteinPct: 1.0,
            fatPct: 0.1,
            carbPct: 6.5,
            defaultServingGrams: 30,
            keywords: ["南瓜", "贝贝南瓜"],
            visionTokens: ["pumpkin", "squash", "butternut"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "steamed-sweet-potato",
            name: "蒸红薯 / 地瓜",
            category: .single,
            kcalPer100g: 86,
            proteinPct: 1.6,
            fatPct: 0.1,
            carbPct: 20.1,
            defaultServingGrams: 30,
            keywords: ["红薯", "地瓜", "番薯", "紫薯"],
            visionTokens: ["sweet_potato", "yam"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "potato",
            name: "蒸熟土豆",
            category: .single,
            kcalPer100g: 77,
            proteinPct: 2.0,
            fatPct: 0.1,
            carbPct: 17.2,
            defaultServingGrams: 30,
            keywords: ["土豆", "马铃薯", "土豆泥"],
            visionTokens: ["potato", "mashed_potato"],
            safetyWarning: "必须彻底煮熟去芽再喂"
        ),
        FoodCalorieReferenceEntry(
            id: "carrot",
            name: "水煮胡萝卜",
            category: .single,
            kcalPer100g: 41,
            proteinPct: 0.9,
            fatPct: 0.2,
            carbPct: 9.6,
            defaultServingGrams: 25,
            keywords: ["胡萝卜", "红萝卜"],
            visionTokens: ["carrot"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "broccoli",
            name: "水煮西兰花",
            category: .single,
            kcalPer100g: 34,
            proteinPct: 2.8,
            fatPct: 0.4,
            carbPct: 6.6,
            defaultServingGrams: 25,
            keywords: ["西兰花", "绿菜花"],
            visionTokens: ["broccoli", "cauliflower", "vegetable", "greens"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "cucumber",
            name: "黄瓜",
            category: .single,
            kcalPer100g: 15,
            proteinPct: 0.7,
            fatPct: 0.1,
            carbPct: 3.6,
            defaultServingGrams: 30,
            keywords: ["黄瓜", "青瓜"],
            visionTokens: ["cucumber", "zucchini"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "apple",
            name: "苹果（去核）",
            category: .single,
            kcalPer100g: 52,
            proteinPct: 0.3,
            fatPct: 0.2,
            carbPct: 13.8,
            defaultServingGrams: 25,
            keywords: ["苹果"],
            visionTokens: ["apple"],
            safetyWarning: "务必去核去籽后再给宠物喂食"
        ),
        FoodCalorieReferenceEntry(
            id: "blueberry",
            name: "蓝莓",
            category: .single,
            kcalPer100g: 57,
            proteinPct: 0.7,
            fatPct: 0.3,
            carbPct: 14.5,
            defaultServingGrams: 15,
            keywords: ["蓝莓"],
            visionTokens: ["blueberry", "berry"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "banana",
            name: "香蕉",
            category: .single,
            kcalPer100g: 89,
            proteinPct: 1.1,
            fatPct: 0.3,
            carbPct: 22.8,
            defaultServingGrams: 20,
            keywords: ["香蕉"],
            visionTokens: ["banana"],
            safetyWarning: "含糖量较高，注意控制单次克重"
        ),
        FoodCalorieReferenceEntry(
            id: "strawberry",
            name: "草莓",
            category: .single,
            kcalPer100g: 32,
            proteinPct: 0.7,
            fatPct: 0.3,
            carbPct: 7.7,
            defaultServingGrams: 20,
            keywords: ["草莓"],
            visionTokens: ["strawberry"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "watermelon",
            name: "西瓜（去籽）",
            category: .single,
            kcalPer100g: 30,
            proteinPct: 0.6,
            fatPct: 0.2,
            carbPct: 7.6,
            defaultServingGrams: 30,
            keywords: ["西瓜"],
            visionTokens: ["watermelon", "melon"],
            safetyWarning: "请去籽去皮，避免高糖多汁引起软便"
        ),

        // 谷物与乳制品
        FoodCalorieReferenceEntry(
            id: "rice",
            name: "熟白米饭",
            category: .single,
            kcalPer100g: 116,
            proteinPct: 2.6,
            fatPct: 0.3,
            carbPct: 25.9,
            defaultServingGrams: 30,
            keywords: ["米饭", "白米饭", "大米粥", "杂粮饭"],
            visionTokens: ["rice", "white_rice", "fried_rice", "grain", "porridge"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "oats",
            name: "熟燕麦",
            category: .single,
            kcalPer100g: 71,
            proteinPct: 2.5,
            fatPct: 1.5,
            carbPct: 12.0,
            defaultServingGrams: 30,
            keywords: ["燕麦", "燕麦片"],
            visionTokens: ["oatmeal", "oats", "cereal"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "yogurt",
            name: "无糖纯酸奶",
            category: .treat,
            kcalPer100g: 62,
            proteinPct: 3.5,
            fatPct: 3.3,
            carbPct: 4.7,
            defaultServingGrams: 20,
            keywords: ["酸奶", "纯酸奶", "希腊酸奶"],
            visionTokens: ["yogurt", "dairy", "cream"],
            safetyWarning: "仅限无木糖醇、无添加糖的纯酸奶；乳糖不耐宠物慎用"
        ),
        FoodCalorieReferenceEntry(
            id: "cheese",
            name: "原味低盐奶酪",
            category: .treat,
            kcalPer100g: 310,
            proteinPct: 22.0,
            fatPct: 24.0,
            carbPct: 2.0,
            defaultServingGrams: 10,
            keywords: ["奶酪", "芝士", "奶酪块"],
            visionTokens: ["cheese"],
            safetyWarning: "奶酪热量与盐分较高，仅建议极少量零食喂食"
        ),
        FoodCalorieReferenceEntry(
            id: "goat-milk",
            name: "冲泡羊奶粉",
            category: .treat,
            kcalPer100g: 68,
            proteinPct: 3.6,
            fatPct: 4.1,
            carbPct: 4.4,
            defaultServingGrams: 50,
            keywords: ["羊奶", "羊奶粉", "宠物奶"],
            visionTokens: ["milk", "beverage"],
            safetyWarning: nil
        ),

        // 宠物成品食品与零食（常用于临时试吃/别人送的罐头猫条）
        FoodCalorieReferenceEntry(
            id: "cat-strip",
            name: "猫条 / 肉泥零食",
            category: .treat,
            kcalPer100g: 68,
            proteinPct: 8.5,
            fatPct: 2.0,
            carbPct: 2.5,
            defaultServingGrams: 15,
            keywords: ["猫条", "肉泥", "舔舔乐", "湿零食"],
            visionTokens: ["puree", "sauce", "paste"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "pet-wet-can",
            name: "宠物主食罐 / 餐包",
            category: .wet,
            kcalPer100g: 98,
            proteinPct: 11.0,
            fatPct: 5.5,
            carbPct: 1.5,
            defaultServingGrams: 85,
            keywords: ["罐头", "主食罐", "餐包", "妙鲜包", "湿粮", "肉罐"],
            visionTokens: ["canned_food", "cat_food", "dog_food", "wet_food"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "pet-dry-kibble",
            name: "宠物膨化干粮",
            category: .dry,
            kcalPer100g: 385,
            proteinPct: 36.0,
            fatPct: 16.0,
            carbPct: 26.0,
            defaultServingGrams: 30,
            keywords: ["猫粮", "狗粮", "犬粮", "膨化粮", "干粮", "颗粒粮"],
            visionTokens: ["kibble", "pet_food", "dog_food", "cat_food", "dry_food"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "pet-baked-kibble",
            name: "低温烘焙粮",
            category: .dry,
            kcalPer100g: 410,
            proteinPct: 42.0,
            fatPct: 18.0,
            carbPct: 20.0,
            defaultServingGrams: 30,
            keywords: ["烘焙粮", "烘焙猫粮", "烘焙犬粮"],
            visionTokens: [],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "freeze-dried-chicken",
            name: "冻干鸡肉粒",
            category: .freeze,
            kcalPer100g: 420,
            proteinPct: 78.0,
            fatPct: 9.0,
            carbPct: 1.0,
            defaultServingGrams: 10,
            keywords: ["冻干鸡", "鸡肉冻干", "冻干粒", "冻干"],
            visionTokens: ["snack", "crouton", "cube"],
            safetyWarning: "纯冻干热量密度高，注意控制单次克重"
        ),
        FoodCalorieReferenceEntry(
            id: "freeze-dried-yolk",
            name: "冻干蛋黄粒",
            category: .freeze,
            kcalPer100g: 620,
            proteinPct: 31.0,
            fatPct: 54.0,
            carbPct: 4.0,
            defaultServingGrams: 6,
            keywords: ["冻干蛋黄", "蛋黄冻干"],
            visionTokens: [],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "jerky-treat",
            name: "风干肉干 / 磨牙零食",
            category: .treat,
            kcalPer100g: 330,
            proteinPct: 58.0,
            fatPct: 7.0,
            carbPct: 5.0,
            defaultServingGrams: 15,
            keywords: ["肉干", "鸡肉干", "鸭肉干", "风干肉", "磨牙棒", "洁齿棒"],
            visionTokens: ["jerky", "dried_meat"],
            safetyWarning: nil
        ),

        // 常见人类餐桌/零食（偶发讨食或临时加餐记录）
        FoodCalorieReferenceEntry(
            id: "bread",
            name: "原味白面包 / 吐司",
            category: .treat,
            kcalPer100g: 265,
            proteinPct: 9.0,
            fatPct: 3.2,
            carbPct: 49.0,
            defaultServingGrams: 20,
            keywords: ["面包", "吐司", "馒头", "花卷"],
            visionTokens: ["bread", "toast", "bun", "bagel", "bakery"],
            safetyWarning: "确认不含葡萄干、巧克力或洋葱等成分"
        ),
        FoodCalorieReferenceEntry(
            id: "sausage",
            name: "肉肠 / 火腿肠",
            category: .treat,
            kcalPer100g: 230,
            proteinPct: 12.0,
            fatPct: 16.0,
            carbPct: 9.0,
            defaultServingGrams: 15,
            keywords: ["火腿肠", "香肠", "肉肠", "烤肠"],
            visionTokens: ["sausage", "hot_dog"],
            safetyWarning: "人类火腿肠含盐和调料较高，建议改用宠物专用肉肠"
        ),
        FoodCalorieReferenceEntry(
            id: "tofu",
            name: "水煮嫩豆腐",
            category: .single,
            kcalPer100g: 76,
            proteinPct: 8.1,
            fatPct: 4.8,
            carbPct: 1.9,
            defaultServingGrams: 30,
            keywords: ["豆腐", "嫩豆腐", "豆干"],
            visionTokens: ["tofu"],
            safetyWarning: nil
        ),
        FoodCalorieReferenceEntry(
            id: "noodles",
            name: "水煮面条",
            category: .treat,
            kcalPer100g: 138,
            proteinPct: 4.5,
            fatPct: 0.8,
            carbPct: 27.5,
            defaultServingGrams: 30,
            keywords: ["面条", "挂面", "乌冬面", "意面"],
            visionTokens: ["noodle", "noodles", "pasta", "spaghetti", "ramen"],
            safetyWarning: "请勿带葱蒜辣油汤底给宠物喂食"
        ),
        FoodCalorieReferenceEntry(
            id: "cake-biscuit",
            name: "蛋糕 / 饼干",
            category: .treat,
            kcalPer100g: 390,
            proteinPct: 6.5,
            fatPct: 18.0,
            carbPct: 51.0,
            defaultServingGrams: 15,
            keywords: ["蛋糕", "饼干", "曲奇", "蛋挞"],
            visionTokens: ["cake", "cookie", "biscuit", "pastry", "dessert", "muffin"],
            safetyWarning: "高糖高脂，务必排查是否含巧克力、木糖醇或葡萄干"
        ),

        // 宠物高危食物提示条目
        FoodCalorieReferenceEntry(
            id: "danger-grape",
            name: "葡萄 / 提子（⚠️高危禁食）",
            category: .treat,
            kcalPer100g: 69,
            proteinPct: 0.7,
            fatPct: 0.2,
            carbPct: 18.1,
            defaultServingGrams: 15,
            keywords: ["葡萄", "提子", "葡萄干"],
            visionTokens: ["grape", "raisin"],
            safetyWarning: "⚠️ 葡萄/葡萄干对猫狗有急性肾损伤风险，请勿喂食！"
        ),
        FoodCalorieReferenceEntry(
            id: "danger-chocolate",
            name: "巧克力（⚠️高危禁食）",
            category: .treat,
            kcalPer100g: 546,
            proteinPct: 4.9,
            fatPct: 31.0,
            carbPct: 61.0,
            defaultServingGrams: 10,
            keywords: ["巧克力", "可可", "黑巧", "布朗尼"],
            visionTokens: ["chocolate", "cocoa", "brownie"],
            safetyWarning: "⚠️ 巧克力含可可碱，对猫狗剧毒，请勿喂食！"
        ),
        FoodCalorieReferenceEntry(
            id: "danger-onion",
            name: "洋葱 / 大葱 / 蒜（⚠️禁食）",
            category: .single,
            kcalPer100g: 40,
            proteinPct: 1.1,
            fatPct: 0.1,
            carbPct: 9.3,
            defaultServingGrams: 10,
            keywords: ["洋葱", "大葱", "大蒜", "蒜蓉", "韭菜"],
            visionTokens: ["onion", "garlic", "scallion", "leek"],
            safetyWarning: "⚠️ 葱蒜类可引起宠物溶血性贫血，请勿喂食！"
        ),
        FoodCalorieReferenceEntry(
            id: "danger-avocado",
            name: "牛油果（⚠️慎食）",
            category: .single,
            kcalPer100g: 160,
            proteinPct: 2.0,
            fatPct: 14.7,
            carbPct: 8.5,
            defaultServingGrams: 20,
            keywords: ["牛油果", "鳄梨"],
            visionTokens: ["avocado"],
            safetyWarning: "⚠️ 牛油果果皮、果核与叶片含 Persin 毒素，不建议直接给宠物喂食！"
        )
    ]

    static func quickSuggestionEntries() -> [FoodCalorieReferenceEntry] {
        let preferredIDs = [
            "chicken-breast", "cat-strip", "pet-wet-can", "pet-dry-kibble",
            "freeze-dried-chicken", "salmon", "basa-fish", "lean-beef",
            "egg-yolk", "whole-egg", "steamed-pumpkin", "steamed-sweet-potato"
        ]
        return preferredIDs.compactMap { targetID in
            entries.first(where: { $0.id == targetID })
        }
    }
}

/// 单项识别出的食物结构（用于界面展示、拆分调整与转单次喂食草稿）
struct RecognizedFoodItem: Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var category: FoodCategory
    var grams: Double
    var kcalPer100g: Double
    var proteinPct: Double
    var fatPct: Double
    var carbPct: Double
    var confidenceLabel: String
    var reason: String
    var safetyWarning: String?

    var totalKcal: Double {
        Swift.max(0, kcalPer100g) * Swift.max(0, grams) / 100.0
    }

    func toOneTimeDraft(sharedNote: String = "") -> OneTimeFeedingDraft {
        OneTimeFeedingDraft(
            id: id,
            foodName: name,
            category: category,
            mode: .single,
            kcalPer100g: kcalPer100g,
            proteinPct: proteinPct,
            fatPct: fatPct,
            carbPct: carbPct,
            grams: grams,
            note: sharedNote
        )
    }
}

enum FoodRecognitionEngineKind: Equatable {
    case visionLLM(model: String)
    case localOffline

    var badgeTitle: String {
        switch self {
        case .visionLLM(let model):
            return "视觉大模型 · \(model)"
        case .localOffline:
            return "本地离线识别"
        }
    }

    var isOnline: Bool {
        switch self {
        case .visionLLM: return true
        case .localOffline: return false
        }
    }
}

struct FoodPhotoRecognitionResult: Equatable {
    var engine: FoodRecognitionEngineKind
    var items: [RecognizedFoodItem]
    var detectedScaleGrams: Double?
    var summaryText: String
    var petSafetyWarning: String?
    var fallbackReason: String?
    var alternativeCandidates: [FoodCalorieReferenceEntry]
    var rawOCRText: String
}

/// 混合食物拍照识别器：优先调用用户配置的视觉大模型识图估重算大卡；未配置或网络异常时自动降级本地 Apple Vision + OCR + 热量库
enum FoodPhotoRecognizer {

    static func recognize(
        image: UIImage,
        pet: PetProfile?,
        existingFoods: [FoodItem],
        userHint: String,
        settings: FoodVisionSettings,
        apiKey: String,
        preferOnline: Bool
    ) async -> FoodPhotoRecognitionResult {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = settings.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpointURL = settings.normalizedInferenceURL()

        if preferOnline,
           settings.isOnlineEnabled,
           !cleanKey.isEmpty,
           !cleanModel.isEmpty,
           let url = endpointURL {
            do {
                let llmResult = try await recognizeViaVisionLLM(
                    image: image,
                    pet: pet,
                    userHint: userHint,
                    endpointURL: url,
                    model: cleanModel,
                    apiKey: cleanKey,
                    usesClaudeMessagesAPI: settings.preset.usesClaudeMessagesAPI
                )
                return llmResult
            } catch {
                var local = await LocalFoodPhotoAnalyzer.analyze(
                    image: image,
                    existingFoods: existingFoods,
                    userHint: userHint
                )
                local.fallbackReason = error.localizedDescription
                return local
            }
        }

        return await LocalFoodPhotoAnalyzer.analyze(
            image: image,
            existingFoods: existingFoods,
            userHint: userHint
        )
    }

    // MARK: - Online Multimodal Vision LLM

    private static func recognizeViaVisionLLM(
        image: UIImage,
        pet: PetProfile?,
        userHint: String,
        endpointURL: URL,
        model: String,
        apiKey: String,
        usesClaudeMessagesAPI: Bool
    ) async throws -> FoodPhotoRecognitionResult {
        guard let jpegData = encodedJPEGData(from: image) else {
            throw NSError(domain: "FoodPhotoRecognizer", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法编码照片图像"])
        }
        let dataURI = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"

        let petDesc: String = {
            guard let pet else { return "宠物（猫或狗）" }
            return "\(pet.species.label)「\(pet.name)」，体重 \(PetFeedingStore.formatDecimal(pet.weightKg))kg"
        }()
        let trimmedHint = userHint.trimmingCharacters(in: .whitespacesAndNewlines)
        let hintLine = trimmedHint.isEmpty ? "" : "\n用户额外补充说明：\(trimmedHint)"

        let systemPrompt = """
        你是专业的宠物营养与食物热量视觉估算助手。用户会拍一张给宠物喂食的食物照片（可能是鲜食肉菜、水果、冻干、罐头、猫条、干粮或人类食物），仅用于单次进食大卡记录。
        请识别图中每一种可食用食物，读取或目测其克重（g），并给出每 100g 热量（kcal/100g）及宏量营养素估算。
        重要规则：
        1. 如果图中能看到电子秤数字（如 45g / 45.0）或包装净含量/分装规格，请优先以秤读数或包装标注作为克重依据；若没有秤，结合碗具、勺子、包装或常见单体尺寸（如1颗蛋黄约18g、1根猫条约15g）合理估算克重。
        2. 如果盘中或碗中有多种明显可区分的食物（例如鸡胸肉 + 蒸南瓜 + 蛋黄），请拆分成 items 数组里的多个对象。
        3. category 必须仅从以下枚举取值："single"（单一原料/鲜肉蔬果蛋）、"dry"（干粮/烘焙粮）、"wet"（罐头/湿粮/餐包）、"freeze"（冻干）、"treat"（零食/营养品/人类餐食）。
        4. 检查是否有对猫狗有毒或高风险的食材（如葡萄、提子、巧克力、洋葱、大蒜、木糖醇、尖锐禽骨、高盐重油人类菜肴），若有请在 petSafetyNote 用简短中文提醒；若安全则填 ""。
        5. 只输出严格合法的 JSON 对象，不要包含任何额外解释文字。JSON 格式如下：
        {
          "items": [
            {
              "name": "水煮鸡胸肉",
              "category": "single",
              "grams": 45,
              "kcalPer100g": 133,
              "totalKcal": 60,
              "proteinPct": 24.6,
              "fatPct": 3.1,
              "carbPct": 0,
              "confidence": "高",
              "reason": "可见白色熟鸡胸肉丝，结合容器体积估算约45g"
            }
          ],
          "scaleReadingGrams": null,
          "overallSummary": "识别到水煮鸡胸肉约45g，约60 kcal",
          "petSafetyNote": ""
        }
        """

        let userText = "请识别这张照片中的食物类型、估算克重并计算大卡。当前记录对象：\(petDesc)。\(hintLine)"

        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": systemPrompt],
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": userText],
                        ["type": "image_url", "image_url": ["url": dataURI]]
                    ]
                ]
            ],
            "temperature": 0.2
        ]

        let contentText: String
        if usesClaudeMessagesAPI {
            contentText = try await ClaudeMessagesClient.send(
                url: endpointURL,
                apiKey: apiKey,
                openAIStylePayload: body,
                timeout: 90
            )
        } else {
            let payload = try JSONSerialization.data(withJSONObject: body)
            var request = URLRequest(url: endpointURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 60
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.httpBody = payload

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw NSError(domain: "FoodPhotoRecognizer", code: -2, userInfo: [NSLocalizedDescriptionKey: "网络响应异常"])
            }
            guard (200...299).contains(http.statusCode) else {
                let msg = FoodVisionSettingsStore.extractErrorMessage(from: data)
                throw FoodVisionSettingsError.invalidServerResponse(statusCode: http.statusCode, message: msg)
            }
            contentText = try extractAssistantMessageContent(from: data)
        }
        let parsed = try parseVisionPayload(from: contentText)

        let scaleReading = parsed.scaleReadingGrams
        var recognizedItems: [RecognizedFoodItem] = parsed.items.compactMap { rawItem in
            let cleanName = (rawItem.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanName.isEmpty else { return nil }

            let resolvedGrams = Swift.max(0.5, rawItem.grams ?? scaleReading ?? 30.0)
            var resolvedKcalPer100g = rawItem.kcalPer100g ?? 0
            if resolvedKcalPer100g <= 0, let totalKcal = rawItem.totalKcal, totalKcal > 0 {
                resolvedKcalPer100g = totalKcal / resolvedGrams * 100.0
            }

            return RecognizedFoodItem(
                name: cleanName,
                category: mapCategory(rawItem.category),
                grams: resolvedGrams,
                kcalPer100g: Swift.max(0, resolvedKcalPer100g),
                proteinPct: Swift.max(0, rawItem.proteinPct ?? 0),
                fatPct: Swift.max(0, rawItem.fatPct ?? 0),
                carbPct: Swift.max(0, rawItem.carbPct ?? 0),
                confidenceLabel: rawItem.confidence ?? "视觉模型",
                reason: rawItem.reason ?? "",
                safetyWarning: nil
            )
        }

        if recognizedItems.isEmpty {
            recognizedItems = [
                RecognizedFoodItem(
                    name: "识别食物",
                    category: .single,
                    grams: scaleReading ?? 30,
                    kcalPer100g: 120,
                    proteinPct: 12,
                    fatPct: 4,
                    carbPct: 5,
                    confidenceLabel: "待确认",
                    reason: "模型未返回明确食物条目，可手动修改",
                    safetyWarning: nil
                )
            ]
        }

        let safety = parsed.petSafetyNote
        let summary = parsed.overallSummary

        return FoodPhotoRecognitionResult(
            engine: .visionLLM(model: model),
            items: recognizedItems,
            detectedScaleGrams: scaleReading,
            summaryText: summary ?? "已识别 \(recognizedItems.count) 项食物，可微调克重与热量后单次记入",
            petSafetyWarning: safety,
            fallbackReason: nil,
            alternativeCandidates: FoodCalorieReferenceCatalog.quickSuggestionEntries(),
            rawOCRText: ""
        )
    }

    private static func encodedJPEGData(from image: UIImage) -> Data? {
        let maxDimension: CGFloat = 1280
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image.jpegData(compressionQuality: 0.78) }

        let scale = Swift.min(1.0, maxDimension / Swift.max(size.width, size.height))
        let targetSize = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let normalized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        if let high = normalized.jpegData(compressionQuality: 0.78), high.count <= 2_200_000 {
            return high
        }
        return normalized.jpegData(compressionQuality: 0.55)
    }

    private static func extractAssistantMessageContent(from data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw NSError(domain: "FoodPhotoRecognizer", code: -3, userInfo: [NSLocalizedDescriptionKey: "模型返回格式不可解析"])
        }

        if let contentString = message["content"] as? String,
           !contentString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return contentString
        }
        if let contentArray = message["content"] as? [[String: Any]] {
            let texts = contentArray.compactMap { $0["text"] as? String }
            let joined = texts.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return joined
            }
        }
        // 推理模型（如 DeepSeek Flash）思维链可能占满输出预算导致正文为空，此时退回思维链内容里提取 JSON
        let reasoningText = (message["reasoning_content"] as? String)
            ?? (message["reasoning"] as? String)
        if let reasoning = reasoningText,
           !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return reasoning
        }
        throw NSError(domain: "FoodPhotoRecognizer", code: -4, userInfo: [NSLocalizedDescriptionKey: "模型未返回文本内容"])
    }

    private static func parseVisionPayload(from rawContent: String) throws -> VisionLLMPayload {
        var cleaned = rawContent
            .replacingOccurrences(of: #"<think>[\s\S]*?</think>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "```json", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 思维链未闭合时（如推理中途被截断），只保留 </think> 之后的正文
        if let closedRange = cleaned.range(of: "</think>") {
            cleaned = String(cleaned[closedRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let jsonRange = firstJSONObjectRange(in: cleaned), !jsonRange.isEmpty else {
            throw jsonParseError(raw: rawContent, detail: "未找到 JSON 对象")
        }
        var jsonText = String(cleaned[jsonRange])
        // 容忍模型常见的尾逗号（如 "a": 1,}）
        jsonText = jsonText.replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)

        guard let root = (try? JSONSerialization.jsonObject(with: Data(jsonText.utf8))) as? [String: Any] else {
            throw jsonParseError(raw: rawContent, detail: "JSON 解析失败")
        }

        let rawItems = (root["items"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
        return VisionLLMPayload(
            items: rawItems.map { rawItem in
                VisionLLMItem(
                    name: flexibleText(rawItem["name"]),
                    category: flexibleText(rawItem["category"]),
                    grams: flexibleNumber(rawItem["grams"]),
                    kcalPer100g: flexibleNumber(rawItem["kcalPer100g"]),
                    totalKcal: flexibleNumber(rawItem["totalKcal"]),
                    proteinPct: flexibleNumber(rawItem["proteinPct"]),
                    fatPct: flexibleNumber(rawItem["fatPct"]),
                    carbPct: flexibleNumber(rawItem["carbPct"]),
                    confidence: flexibleText(rawItem["confidence"]),
                    reason: flexibleText(rawItem["reason"])
                )
            },
            scaleReadingGrams: flexibleNumber(root["scaleReadingGrams"]),
            overallSummary: flexibleText(root["overallSummary"]),
            petSafetyNote: flexibleText(root["petSafetyNote"])
        )
    }

    /// 括号配平地提取首个完整 JSON 对象（避免 prose 中出现 `}` 时截断）
    private static func firstJSONObjectRange(in text: String) -> Range<String.Index>? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let char = text[index]
            if escaped {
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else if char == "\"" {
                inString.toggle()
            } else if !inString {
                if char == "{" {
                    depth += 1
                } else if char == "}" {
                    depth -= 1
                    if depth == 0 { return start..<text.index(after: index) }
                }
            }
            index = text.index(after: index)
        }
        return start..<text.endIndex
    }

    private static func jsonParseError(raw: String, detail: String) -> NSError {
        let snippet = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let short = snippet.count > 80 ? String(snippet.prefix(80)) + "…" : snippet
        let shown = short.isEmpty ? "无内容" : short
        return NSError(
            domain: "FoodPhotoRecognizer",
            code: -6,
            userInfo: [NSLocalizedDescriptionKey: "模型未返回规范 JSON 数据（\(detail)）：\(shown)"]
        )
    }

    /// 字段级宽容转换：数值字段允许字符串（如 "45克"、"约45g"），坏字段仅置空而不拖垮整个识别结果
    private static func flexibleNumber(_ raw: Any?) -> Double? {
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            return number.doubleValue
        }
        if let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let cleaned = text
                .replacingOccurrences(of: "g", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "kcal", with: "", options: .caseInsensitive)
                .replacingOccurrences(of: "克", with: "")
                .replacingOccurrences(of: "大卡", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let direct = Double(cleaned) {
                return direct
            }
            return cleaned.range(of: #"-?[0-9]+(?:\.[0-9]+)?"#, options: .regularExpression)
                .flatMap { Double(cleaned[$0]) }
        }
        return nil
    }

    private static func flexibleText(_ raw: Any?) -> String? {
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return "\(number)"
        }
        return nil
    }

    private struct VisionLLMPayload {
        let items: [VisionLLMItem]
        let scaleReadingGrams: Double?
        let overallSummary: String?
        let petSafetyNote: String?
    }

    private struct VisionLLMItem {
        let name: String?
        let category: String?
        let grams: Double?
        let kcalPer100g: Double?
        let totalKcal: Double?
        let proteinPct: Double?
        let fatPct: Double?
        let carbPct: Double?
        let confidence: String?
        let reason: String?
    }

    private static func mapCategory(_ raw: String?) -> FoodCategory {
        let lower = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "dry", "干粮", "干粮/烘焙", "膨化粮", "烘焙粮":
            return .dry
        case "wet", "湿粮", "罐头", "罐头/湿粮", "餐包":
            return .wet
        case "freeze", "冻干":
            return .freeze
        case "treat", "零食", "零食/营养品", "人类餐食":
            return .treat
        default:
            return .single
        }
    }
}

// MARK: - Pure Local Offline Analyzer (Apple Vision Classify + OCR Scale/Package + Calorie Catalog)

private enum LocalFoodPhotoAnalyzer {

    private struct OCRBox {
        let text: String
        let normalized: String
        let box: CGRect
    }

    private struct HumanNutritionTable {
        var kcalPer100g: Double?
        var proteinPct: Double?
        var fatPct: Double?
        var carbPct: Double?
        var servingGrams: Double?
    }

    static func analyze(
        image: UIImage,
        existingFoods: [FoodItem],
        userHint: String
    ) async -> FoodPhotoRecognitionResult {
        guard let cgImage = normalizedCGImage(from: image) else {
            return emptyFallbackResult(userHint: userHint)
        }

        let baseOrientation = cgOrientation(from: image.imageOrientation)
        let referenceFoodsSnapshot = existingFoods
        let hintCopy = userHint.trimmingCharacters(in: .whitespacesAndNewlines)
        let petLabelOCR = try? await NutritionLabelOCR.recognize(image: image)

        return await Task.detached(priority: .userInitiated) {
            // 1. 本地 OCR 提取文字（电子秤数字、净含量、成分表、包装关键字）
            var boxes = recognizeTextBoxes(cgImage: cgImage, orientation: baseOrientation)
            if boxes.isEmpty {
                for alt in [CGImagePropertyOrientation.up, .left, .right, .down] where alt != baseOrientation {
                    let cand = recognizeTextBoxes(cgImage: cgImage, orientation: alt)
                    if !cand.isEmpty {
                        boxes = cand
                        break
                    }
                }
            }
            let rawOCR = rowJoinedText(from: boxes, useNormalized: false)
            let normalizedOCR = rowJoinedText(from: boxes, useNormalized: true)
            let combinedSearchText = hintCopy.isEmpty ? normalizedOCR : "\(hintCopy)\n\(normalizedOCR)"

            // 2. 尝试读取电子秤读数、包装净含量与人类/宠物营养表
            let scaleGrams = extractScaleReadingGrams(from: boxes, fullText: normalizedOCR)
            let packageGrams = extractPackageNetWeightGrams(from: normalizedOCR)
            let hintGrams = extractHintGrams(from: hintCopy)
            let detectedGrams = hintGrams ?? scaleGrams ?? packageGrams

            let humanTable = parseHumanNutritionTable(from: normalizedOCR)

            // 3. 本地图像分类（VNClassifyImageRequest）
            let visionLabels = classifyImage(cgImage: cgImage, orientation: baseOrientation)

            // 4. 匹配参考词典与已有进食项目（只读参考，绝不修改进食项目库）
            let catalogMatches = rankCatalogMatches(
                searchText: combinedSearchText,
                visionLabels: visionLabels
            )
            let existingMatches = matchExistingFoods(
                searchText: combinedSearchText,
                foods: referenceFoodsSnapshot
            )

            // 5. 组装识别条目
            var items: [RecognizedFoodItem] = []

            // 情况 A：识别到包装营养表（人类零食/食品营养成分表 或 宠物成分分析保证值）
            if let humanKcal = humanTable.kcalPer100g, humanKcal > 0 {
                let name = catalogMatches.first?.name ?? existingMatches.first?.name ?? "包装食品（成分表识别）"
                let grams = detectedGrams ?? humanTable.servingGrams ?? catalogMatches.first?.defaultServingGrams ?? 30
                items.append(
                    RecognizedFoodItem(
                        name: name,
                        category: catalogMatches.first?.category ?? .treat,
                        grams: grams,
                        kcalPer100g: humanKcal,
                        proteinPct: humanTable.proteinPct ?? 0,
                        fatPct: humanTable.fatPct ?? 0,
                        carbPct: humanTable.carbPct ?? 0,
                        confidenceLabel: "包装成分表",
                        reason: "已按包装营养成分表（含 kJ→kcal 换算）计算热量密度",
                        safetyWarning: catalogMatches.first?.safetyWarning
                    )
                )
            } else if let petLabel = petLabelOCR, petLabel.matchedNutrientCount >= 2 {
                let preview = FoodItem(
                    name: petLabel.suggestedName ?? catalogMatches.first?.name ?? "包装宠粮（成分表识别）",
                    suitableFor: petLabel.suggestedSuitability ?? .both,
                    category: petLabel.suggestedCategory ?? .dry,
                    mode: .ratio,
                    formulaType: petLabel.kcalPer100g != nil ? .manualME : .modifiedAtwater,
                    isDryMatterBasis: petLabel.isDryMatterBasis,
                    proteinPct: petLabel.proteinPct ?? 30,
                    fatPct: petLabel.fatPct ?? 12,
                    fiberPct: petLabel.fiberPct ?? 3,
                    ashPct: petLabel.ashPct ?? 6,
                    moisturePct: petLabel.moisturePct ?? 10,
                    manualKcalPer100g: petLabel.kcalPer100g ?? 360
                )
                let nut = preview.nutrition
                let grams = detectedGrams ?? catalogMatches.first?.defaultServingGrams ?? 30
                items.append(
                    RecognizedFoodItem(
                        name: preview.name,
                        category: preview.category,
                        grams: grams,
                        kcalPer100g: nut.kcalPer100g,
                        proteinPct: nut.proteinPct,
                        fatPct: nut.fatPct,
                        carbPct: nut.carbPct,
                        confidenceLabel: "宠粮成分表",
                        reason: "已识别包装保证值并换算每100g热量",
                        safetyWarning: nil
                    )
                )
            }

            // 情况 B：文字关键字或图像分类命中常见食物/宠物食材
            if items.isEmpty {
                if let matchedExisting = existingMatches.first, catalogMatches.isEmpty || !hintCopy.isEmpty {
                    let nut = matchedExisting.nutrition
                    let grams = detectedGrams ?? (matchedExisting.servingGrams > 0 ? matchedExisting.servingGrams : 30)
                    let weightNote = detectedGrams != nil ? "已读取图中克重" : "已按参考份量预填，请按实际称重微调"
                    items.append(
                        RecognizedFoodItem(
                            name: matchedExisting.name,
                            category: matchedExisting.category,
                            grams: grams,
                            kcalPer100g: nut.kcalPer100g,
                            proteinPct: nut.proteinPct,
                            fatPct: nut.fatPct,
                            carbPct: nut.carbPct,
                            confidenceLabel: "本地匹配",
                            reason: "参考同类热量密度（\(weightNote)，不会新增进食项目）",
                            safetyWarning: nil
                        )
                    )
                } else if let top = catalogMatches.first {
                    let grams = detectedGrams ?? top.defaultServingGrams
                    let weightNote = detectedGrams != nil ? "已识别秤面/包装克重 \(PetFeedingStore.formatGrams(grams))g" : "未拍到电子秤克重，已按常见份量预估"
                    items.append(
                        RecognizedFoodItem(
                            name: top.name,
                            category: top.category,
                            grams: grams,
                            kcalPer100g: top.kcalPer100g,
                            proteinPct: top.proteinPct,
                            fatPct: top.fatPct,
                            carbPct: top.carbPct,
                            confidenceLabel: "本地估算",
                            reason: weightNote,
                            safetyWarning: top.safetyWarning
                        )
                    )
                }
            }

            // 情况 C：未命中明确食材时提供可编辑兜底项 + 常见食物快捷候选
            if items.isEmpty {
                let fallbackGrams = detectedGrams ?? 30
                let labelPreview = visionLabels
                    .filter { !ignoredGenericLabels.contains($0.identifier.lowercased()) }
                    .prefix(3)
                    .map(\.identifier)
                    .joined(separator: ", ")
                let reasonText = labelPreview.isEmpty
                    ? "本地未识别出具体食物，请从下方快捷选择或手动修改名称与克重"
                    : "本地图像线索（\(labelPreview)）不够明确，请点击下方候选或手动确认"
                items.append(
                    RecognizedFoodItem(
                        name: hintCopy.isEmpty ? "待确认食物" : String(hintCopy.prefix(16)),
                        category: .single,
                        grams: fallbackGrams,
                        kcalPer100g: 130,
                        proteinPct: 18,
                        fatPct: 4,
                        carbPct: 2,
                        confidenceLabel: "待确认",
                        reason: reasonText,
                        safetyWarning: nil
                    )
                )
            }

            let safety = collectSafetyWarning(
                items: items,
                searchText: combinedSearchText,
                visionLabels: visionLabels
            )

            var candidates = catalogMatches
            for quick in FoodCalorieReferenceCatalog.quickSuggestionEntries() where !candidates.contains(quick) {
                candidates.append(quick)
            }

            let summary: String = {
                if let g = scaleGrams {
                    return "本地离线识别完成 · 检测到秤面/标签克重约 \(PetFeedingStore.formatGrams(g))g（可随时微调）"
                }
                if let pkg = packageGrams {
                    return "本地离线识别完成 · 检测到包装克重 \(PetFeedingStore.formatGrams(pkg))g"
                }
                return "本地离线识别完成 · 克重已按常见份量预估，请按实际微调（配置视觉大模型可看图直接估重）"
            }()

            return FoodPhotoRecognitionResult(
                engine: .localOffline,
                items: items,
                detectedScaleGrams: detectedGrams,
                summaryText: summary,
                petSafetyWarning: safety,
                fallbackReason: nil,
                alternativeCandidates: Array(candidates.prefix(10)),
                rawOCRText: rawOCR
            )
        }.value
    }

    private static func emptyFallbackResult(userHint: String) -> FoodPhotoRecognitionResult {
        FoodPhotoRecognitionResult(
            engine: .localOffline,
            items: [
                RecognizedFoodItem(
                    name: userHint.isEmpty ? "待确认食物" : String(userHint.prefix(16)),
                    category: .single,
                    grams: 30,
                    kcalPer100g: 130,
                    proteinPct: 18,
                    fatPct: 4,
                    carbPct: 2,
                    confidenceLabel: "待确认",
                    reason: "无法读取照片像素，请手动调整",
                    safetyWarning: nil
                )
            ],
            detectedScaleGrams: nil,
            summaryText: "请手动确认食物名称与克重",
            petSafetyWarning: nil,
            fallbackReason: nil,
            alternativeCandidates: FoodCalorieReferenceCatalog.quickSuggestionEntries(),
            rawOCRText: ""
        )
    }

    // MARK: - Vision OCR & Classification

    private static func recognizeTextBoxes(cgImage: CGImage, orientation: CGImagePropertyOrientation) -> [OCRBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.012

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try? handler.perform([request])

        let observations = request.results ?? []
        return observations.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            let norm = raw
                .replacingOccurrences(of: "：", with: ":")
                .replacingOccurrences(of: "％", with: "%")
                .replacingOccurrences(of: "，", with: ".")
            return OCRBox(text: raw, normalized: norm, box: obs.boundingBox)
        }.sorted { lhs, rhs in
            if abs(lhs.box.midY - rhs.box.midY) > 0.025 {
                return lhs.box.midY > rhs.box.midY
            }
            return lhs.box.minX < rhs.box.minX
        }
    }

    private static func rowJoinedText(from boxes: [OCRBox], useNormalized: Bool) -> String {
        guard !boxes.isEmpty else { return "" }
        var rows: [[OCRBox]] = []
        for box in boxes {
            if let lastRow = rows.last,
               let anchor = lastRow.first,
               abs(anchor.box.midY - box.box.midY) <= Swift.max(anchor.box.height, box.box.height) * 0.7 {
                rows[rows.count - 1].append(box)
            } else {
                rows.append([box])
            }
        }
        return rows.map { row in
            row.sorted { $0.box.minX < $1.box.minX }
                .map { useNormalized ? $0.normalized : $0.text }
                .joined(separator: " ")
        }.joined(separator: "\n")
    }

    private static func classifyImage(cgImage: CGImage, orientation: CGImagePropertyOrientation) -> [(identifier: String, confidence: Float)] {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try? handler.perform([request])
        let obs = request.results ?? []
        return obs
            .filter { $0.confidence >= 0.06 }
            .sorted { $0.confidence > $1.confidence }
            .prefix(15)
            .map { ($0.identifier, $0.confidence) }
    }

    private static let ignoredGenericLabels: Set<String> = [
        "food", "dish", "plate", "bowl", "tableware", "cutlery", "spoon", "fork",
        "chopsticks", "structure", "indoor", "room", "material", "container",
        "kitchen_appliance", "electronic_device", "cup", "mug"
    ]

    // MARK: - Scale & Package Weight Extraction

    private static func extractScaleReadingGrams(from boxes: [OCRBox], fullText: String) -> Double? {
        // 1. 排除营养表常见的 "/100g"、"每100g"、"每100克"
        let cleanedText = fullText.replacingOccurrences(
            of: #"(?:每|/)\s*100\s*(?:g|克)"#,
            with: " ",
            options: .regularExpression
        )

        // 2. 优先匹配带明确克/千克/盎司单位的数值（仅在存在成分表特征时跳过 100g 基准）
        let looksLikeNutritionTable = fullText.contains("营养成分")
            || fullText.contains("能量")
            || fullText.contains("粗蛋白")
            || fullText.localizedCaseInsensitiveContains("kcal")
            || fullText.localizedCaseInsensitiveContains("kJ")
        let unitPatterns: [(pattern: String, multiplier: Double)] = [
            (#"(?<![0-9/\.])([0-9]{1,4}(?:\.[0-9]{1,2})?)\s*(?:(?<![a-zA-Z])g(?![a-zA-Z])|克)"#, 1.0),
            (#"(?<![0-9/\.])([0-9]{1,2}(?:\.[0-9]{1,3})?)\s*(?:(?<![a-zA-Z])kg(?![a-zA-Z])|千克)"#, 1000.0),
            (#"(?<![0-9/\.])([0-9]{1,3}(?:\.[0-9]{1,2})?)\s*(?<![a-zA-Z])oz(?![a-zA-Z])"#, 28.3495),
        ]
        for (pattern, multiplier) in unitPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                let matches = regex.matches(in: cleanedText, range: NSRange(cleanedText.startIndex..., in: cleanedText))
                for match in matches {
                    if let r = Range(match.range(at: 1), in: cleanedText),
                       let val = Double(cleanedText[r]) {
                        let grams = val * multiplier
                        if (1.0...2500.0).contains(grams) {
                            if looksLikeNutritionTable && abs(grams - 100.0) < 0.01 {
                                continue
                            }
                            return (grams * 10).rounded() / 10
                        }
                    }
                }
            }
        }

        // 3. 若画面出现电子秤词汇（TARE/ZERO/UNIT/g/ml），匹配大号孤立数字框（如 "45.2" 或 "68"）
        let hasScaleCue = fullText.localizedCaseInsensitiveContains("tare")
            || fullText.localizedCaseInsensitiveContains("zero")
            || fullText.localizedCaseInsensitiveContains("unit")
            || fullText.localizedCaseInsensitiveContains("g/ml")
            || fullText.localizedCaseInsensitiveContains("lb:oz")
        if hasScaleCue {
            let largeNumbers = boxes.compactMap { box -> (height: CGFloat, value: Double)? in
                let trimmed = box.normalized.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let regex = try? NSRegularExpression(pattern: #"^([0-9]{1,4}(?:\.[0-9]{1,2})?)$"#),
                      let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                      let r = Range(match.range(at: 1), in: trimmed),
                      let val = Double(trimmed[r]),
                      (1.0...2000.0).contains(val) else {
                    return nil
                }
                return (box.box.height, val)
            }
            if let prominent = largeNumbers.max(by: { $0.height < $1.height }) {
                return (prominent.value * 10).rounded() / 10
            }
        }

        return nil
    }

    private static func extractPackageNetWeightGrams(from text: String) -> Double? {
        let patterns: [(pattern: String, multiplier: Double)] = [
            (#"(?:净含量|净重|规格)[:：\s]*([0-9]+(?:\.[0-9]+)?)\s*(?:g|克)"#, 1.0),
            (#"(?:净含量|净重|规格)[:：\s]*([0-9]+(?:\.[0-9]+)?)\s*(?:kg|千克)"#, 1000.0),
            (#"([0-9]+(?:\.[0-9]+)?)\s*(?:g|克)\s*[×\*x]\s*[0-9]+"#, 1.0),
        ]
        for (pattern, multiplier) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let r = Range(match.range(at: 1), in: text),
               let val = Double(text[r]) {
                let grams = val * multiplier
                if (1.0...5000.0).contains(grams) {
                    return (grams * 10).rounded() / 10
                }
            }
        }
        return nil
    }

    private static func extractHintGrams(from hint: String) -> Double? {
        guard !hint.isEmpty else { return nil }
        if let regex = try? NSRegularExpression(pattern: #"([0-9]+(?:\.[0-9]+)?)\s*(?:g|克)"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: hint, range: NSRange(hint.startIndex..., in: hint)),
           let r = Range(match.range(at: 1), in: hint),
           let val = Double(hint[r]),
           (0.5...5000.0).contains(val) {
            return val
        }
        return nil
    }

    // MARK: - Human Nutrition Table Parser (GB 28050)

    private static func parseHumanNutritionTable(from text: String) -> HumanNutritionTable {
        var table = HumanNutritionTable()
        guard text.contains("能量") || text.localizedCaseInsensitiveContains("Energy") else {
            return table
        }

        // 检查是否按「每份 X g」而非每 100g 标注
        var perServingFactor: Double = 1.0
        if !text.contains("100g") && !text.contains("100克") && !text.contains("100ml"),
           let regex = try? NSRegularExpression(pattern: #"每份\s*[\(（]?\s*([0-9]+(?:\.[0-9]+)?)\s*(?:g|克|ml|毫升)"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(match.range(at: 1), in: text),
           let servingG = Double(text[r]),
           servingG > 0 {
            table.servingGrams = servingG
            perServingFactor = 100.0 / servingG
        }

        if let kj = firstMatchedNumber(in: text, pattern: #"能量[^\d\n]{0,12}([0-9]+(?:\.[0-9]+)?)\s*(?:千焦|kJ)"#) {
            table.kcalPer100g = (kj / 4.184) * perServingFactor
        } else if let kcal = firstMatchedNumber(in: text, pattern: #"能量[^\d\n]{0,12}([0-9]+(?:\.[0-9]+)?)\s*(?:千卡|大卡|kcal)"#) {
            table.kcalPer100g = kcal * perServingFactor
        }

        if let p = firstMatchedNumber(in: text, pattern: #"蛋白质[^\d\n]{0,12}([0-9]+(?:\.[0-9]+)?)\s*(?:g|克)"#) {
            table.proteinPct = p * perServingFactor
        }
        if let f = firstMatchedNumber(in: text, pattern: #"脂肪[^\d\n]{0,12}([0-9]+(?:\.[0-9]+)?)\s*(?:g|克)"#) {
            table.fatPct = f * perServingFactor
        }
        if let c = firstMatchedNumber(in: text, pattern: #"碳水化合物[^\d\n]{0,12}([0-9]+(?:\.[0-9]+)?)\s*(?:g|克)"#) {
            table.carbPct = c * perServingFactor
        }

        return table
    }

    private static func firstMatchedNumber(in text: String, pattern: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Double(text[range])
    }

    // MARK: - Catalog & Reference Matching

    private static func rankCatalogMatches(
        searchText: String,
        visionLabels: [(identifier: String, confidence: Float)]
    ) -> [FoodCalorieReferenceEntry] {
        var scored: [(entry: FoodCalorieReferenceEntry, score: Double)] = []

        for entry in FoodCalorieReferenceCatalog.entries {
            var score = 0.0

            for kw in entry.keywords {
                if searchText.localizedCaseInsensitiveContains(kw) {
                    score += 10.0 + Double(kw.count)
                }
            }

            for (identifier, conf) in visionLabels {
                let lowerID = identifier.lowercased()
                if entry.visionTokens.contains(where: { token in
                    lowerID == token || lowerID.contains(token) || token.contains(lowerID)
                }) {
                    score += Double(conf) * 12.0
                }
            }

            if score > 0.5 {
                scored.append((entry, score))
            }
        }

        return scored
            .sorted { $0.score > $1.score }
            .map(\.entry)
    }

    private static func matchExistingFoods(searchText: String, foods: [FoodItem]) -> [FoodItem] {
        guard !searchText.isEmpty else { return [] }
        return foods.filter { food in
            let clean = food.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 2 else { return false }
            return searchText.localizedCaseInsensitiveContains(clean)
        }
    }

    private static func collectSafetyWarning(
        items: [RecognizedFoodItem],
        searchText: String,
        visionLabels: [(identifier: String, confidence: Float)]
    ) -> String? {
        if let itemWarning = items.compactMap(\.safetyWarning).first(where: { !$0.isEmpty }) {
            return itemWarning
        }

        let toxicRules: [(tokens: [String], message: String)] = [
            (["葡萄", "提子", "grape", "raisin"], "⚠️ 检测到疑似葡萄/提子成分，猫狗误食可能导致急性肾损伤！"),
            (["巧克力", "chocolate", "cocoa"], "⚠️ 检测到疑似巧克力成分，可可碱对猫狗有剧毒！"),
            (["洋葱", "大蒜", "onion", "garlic"], "⚠️ 检测到疑似葱蒜成分，可能引起猫狗溶血性贫血！"),
            (["木糖醇", "xylitol"], "⚠️ 检测到木糖醇字样，木糖醇对狗狗有严重低血糖与肝衰竭风险！"),
            (["牛油果", "avocado"], "⚠️ 检测到疑似牛油果成分，果皮与果核对宠物有风险，请勿直接喂食！")
        ]

        let labelJoined = visionLabels.map(\.identifier).joined(separator: " ")
        let haystack = "\(searchText) \(labelJoined)"
        for rule in toxicRules {
            if rule.tokens.contains(where: { haystack.localizedCaseInsensitiveContains($0) }) {
                return rule.message
            }
        }
        return nil
    }

    // MARK: - Image Helpers

    private static func normalizedCGImage(from image: UIImage) -> CGImage? {
        if let cg = image.cgImage {
            return cg
        }
        let renderer = UIGraphicsImageRenderer(size: image.size)
        let rendered = renderer.image { _ in
            image.draw(at: .zero)
        }
        return rendered.cgImage
    }

    private static func cgOrientation(from uiOrientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch uiOrientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}
