"""配置工具的默认兑换条目补全与排序逻辑（无 Qt 依赖，PC 配置工具与移动端共用）。

从 config_ui.py 抽出，保持行为一致。
"""
from __future__ import annotations

import functools

from config import (
    AccountConfig,
    ComicConfig,
    ComicExchangeItemConfig,
    DnfHelperChronicleExchangeItemConfig,
    DnfHelperInfoConfig,
    ExchangeItemConfig,
    XinYueAppOperationConfig,
    XinYueOperationConfig,
)
from db import DnfHelperChronicleExchangeListDB
from log import color, logger


def fill_default_djc_exchange_items(cfg: AccountConfig):
    # 特殊处理下道聚城兑换，若相应配置不存在，则加上默认不领取的配置，确保界面显示出来
    biz_to_default_item_info: dict[str, dict[str, str | list[tuple[str, str]]]] = {
        "dnf": {
            "iActionId": "",
            "iType": "",
            "items": [
                ("3089", "高级装扮兑换券（7天）（每周限量1次）"),
                ("3120", "魔界抗疲劳秘药（10点）（每周限量1次）"),
                ("3088", "装备品级调整箱（2个）（每月限兑1次）"),
                ("110", "成长之契约（3天）（每年限兑5次）"),
                ("107", "达人之契约（3天）（每天限兑2次）"),
                ("382", "晶之契约（3天）（每天限兑2次）"),
                ("381", "复活币（每天限兑2次）"),
                ("754", "装扮属性调整箱（高级）（1个）（每天限兑1次）"),
                ("383", "闪亮的雷米援助(15个)"),
            ],
        },
        "fz": {
            "iActionId": "29657",
            "iType": "26",
            "items": [
                ("4376", "[每周]艾芙娜委托 1（1个）（每月限兑1次）"),
                ("4377", "[每日]艾芙娜委托完成券（3个）（每周限兑1次）"),
                ("4375", "交易牌x5（每日限兑1次）"),
                ("4374", "复活羽毛x5（每日限兑1次）"),
                ("4373", "跳跃精华x5（每日限兑1次）"),
                ("4389", "命运方舟惊喜抽奖宝箱（每日限兑5次）"),
            ],
        },
    }
    # 已经废弃的道具信息
    biz_to_deprecated_item_info: dict[str, dict[str, str | list[tuple[str, str]]]] = {
        "dnf": {
            "iActionId": "",
            "iType": "",
            "items": [
                ("111", "高级装扮兑换券（无期限）（活动期间5次）"),
                ("753", "装备品级调整箱（5个）（每天限兑2次）"),
                ("755", "魔界抗疲劳秘药（10点）（每天限兑1次）"),
            ],
        },
    }

    exchange_items: list[ExchangeItemConfig] = []

    # 初始化列表，剔除已废弃的道具
    for item in cfg.exchange_items:
        deprecated = False
        for sBizCode, default_item_info in biz_to_deprecated_item_info.items():
            if item.sBizCode != sBizCode:
                continue

            for iGoodsId, sGoodsName in default_item_info["items"]:
                if item.iGoodsId == iGoodsId:
                    deprecated = True
                    logger.warning(
                        color("bold_yellow") + f"道聚城道具 {sGoodsName} {iGoodsId} 已废弃，将从配置中移除"
                    )
                    break

        if not deprecated:
            exchange_items.append(item)

    # 记录下已有的配置的信息，方便去重
    all_item_biz_ids = set()
    for item in exchange_items:
        all_item_biz_ids.add((item.sBizCode, item.iGoodsId))

    for sBizCode, default_item_info in biz_to_default_item_info.items():
        iActionId = default_item_info["iActionId"]
        iType = default_item_info["iType"]

        for iGoodsId, sGoodsName in default_item_info["items"]:
            if (sBizCode, iGoodsId) in all_item_biz_ids:
                continue
            all_item_biz_ids.add((sBizCode, iGoodsId))

            item = ExchangeItemConfig()
            item.iGoodsId = iGoodsId
            item.sGoodsName = sGoodsName
            item.count = 0
            item.iActionId = iActionId  # type: ignore
            item.iType = iType  # type: ignore
            item.sBizCode = sBizCode
            exchange_items.append(item)

    cfg.exchange_items = exchange_items


def fill_default_xinyue_exchange_items(cfg: AccountConfig, remove_fake_id_items: bool = False):
    _minus_id = 0

    def gen_fake_default_item_with_decrease_minus_id(item_name: str) -> tuple[int, str]:
        nonlocal _minus_id
        _minus_id = _minus_id - 1

        marker = "-" * 5

        return (_minus_id, f"{marker} {item_name} {marker}")

    def is_fake_id_for_display(xyop_cfg: XinYueOperationConfig) -> bool:
        """
        为了配置工具更加美观，在配置工具展示时，会添加一些id为负数，名称为接下来条目的类别的条目
        在启动初始化时，会添加这些虚假配置，并参数排序，从而看起来比较直观
        在保存前，会从配置中移除，而界面部分会继续显示，从而不影响实际操作
        """
        return xyop_cfg.iFlowId < 0

    # 特殊处理下心悦兑换，若相应配置不存在，则加上默认不领取的配置，确保界面显示出来，方便用户进行配置
    default_items = [
        gen_fake_default_item_with_decrease_minus_id("以上为已配置兑换的道具，优先展示"),
        (131708, "抗疲劳秘药30*1-（日限3）-成就点：30"),
        (130822, "抗疲劳秘药5-（每日3次）-10勇士币"),
        (130823, "抗疲劳秘药10-（每日3次）-20勇士币"),
        (130824, "抗疲劳秘药20*1-（每日3次）-40勇士币"),
        (130825, "抗疲劳秘药30*1-（每日3次）-60勇士币"),
        (131698, "装备提升礼盒-（日限20）-成就点：10"),
        # (912508, "新版装备提升礼盒(需30点勇士币)(每日20次)（可批量兑换）"),
        (130821, "装备提升礼盒-（每日20次）-30勇士币"),
        (131671, "复活币礼盒*3-（日限10）-成就点：8"),
        # (821281, "新版复活币*1(日限100)(需1点勇士币)（可批量兑换）"),
        (130788, "复活币礼盒（1个）-（每日100次）-1勇士币"),
        (130827, "高级装扮兑换券-（每月1次）-400勇士币"),
        #
        # 其他的可兑换条目，则按照对应页面的处理流程来操作
        # hack: 下面不需要过滤掉上面优先展示的条目，因为后续添加配置的代码中，会确保按顺序处理，且不重复添加
        gen_fake_default_item_with_decrease_minus_id("普通兑换"),
        (130788, "复活币礼盒（1个）-（每日100次）-1勇士币"),
        (130819, "华丽的徽章神秘礼盒-（每日1次）-28勇士币"),
        (130820, "神秘契约礼包-（每日20次）-10勇士币"),
        (130821, "装备提升礼盒-（每日20次）-30勇士币"),
        (130822, "抗疲劳秘药5-（每日3次）-10勇士币"),
        (130823, "抗疲劳秘药10-（每日3次）-20勇士币"),
        (130824, "抗疲劳秘药20*1-（每日3次）-40勇士币"),
        (130825, "抗疲劳秘药30*1-（每日3次）-60勇士币"),
        (130826, "物品栏扩展券-（限制200次）-150勇士币"),
        (130827, "高级装扮兑换券-（每月1次）-400勇士币"),
        (130829, "华丽的徽章自选礼盒-（每周3次）-150勇士币"),
        (130831, "升级券（50-109）-（每月1次）-100勇士币"),
        (130832, "金库升级工具-（限200次）-400勇士币"),
        #
        gen_fake_default_item_with_decrease_minus_id("心悦兑换"),
        (130833, "骑士贞德*1-600勇士币"),
        (130956, "巫女桔梗*1-600勇士币"),
        (130957, "女仆十六夜*1-600勇士币"),
        (130958, "忍者千代火舞*1-600勇士币"),
        (130959, "帅帅小木偶*1-600勇士币"),
        (130960, "美美小木偶*1-600勇士币"),
        (130961, "咕咕鸡*1-600勇士币"),
        (131042, "铜色皮特兰猪*1-600勇士币"),
        (131043, "霓裳仙子*1-600勇士币"),
        (131044, "枯灵*1-600勇士币"),
        (131045, "沙滩排球*1-600勇士币"),
        (131046, "小柳树*1-600勇士币"),
        #
        gen_fake_default_item_with_decrease_minus_id("成就点兑换"),
        gen_fake_default_item_with_decrease_minus_id(" 镖局宝库"),
        (131671, "复活币礼盒*3-（日限10）-成就点：8"),
        (131695, "神器符文自选礼盒-（日限20）-成就点：8"),
        (131696, "装备品级调整箱礼盒 (1个)-（日限1）-成就点：10"),
        (131697, "神秘契约礼包（1天）-（日限20）-成就点：20"),
        (131698, "装备提升礼盒-（日限20）-成就点：10"),
        (131699, "华丽的徽章神秘礼盒-（日限20）-成就点：20"),
        (131708, "抗疲劳秘药30*1-（日限3）-成就点：30"),
        (131709, "升级券（50-109）-（月限1）-成就点：50"),
        gen_fake_default_item_with_decrease_minus_id(" 专属光环"),
        (132380, "腾龙光环（心悦1）-330成就点"),
        (133120, "腾龙光环（心悦2-3）-330成就点"),
        (133123, "腾龙光环（心悦4-5）-330成就点"),
        (133124, "星空射手光环（心悦1）-330成就点"),
        (133125, "星空射手光环（心悦2-3）-330成就点"),
        (133127, "星空射手光环（心悦4-5）-330成就点"),
        (133128, "星恋双鱼（心悦1）-330成就点"),
        (133131, "星恋双鱼（心悦2-3）-330成就点"),
        (133133, "星恋双鱼（心悦4-5）-330成就点"),
        (133135, "星愿天蝎（心悦1）-330成就点"),
        (133137, "星愿天蝎（心悦2-3）-330成就点"),
        (133138, "星愿天蝎（心悦4-5）-330成就点"),
        gen_fake_default_item_with_decrease_minus_id(" 专属宠物"),
        (133139, "天小蝎（心悦1）-260成就点"),
        (133141, "天小蝎（心悦2-3）-260成就点"),
        (133142, "天小蝎（心悦4-5）-260成就点"),
        (133143, "羊小咩（心悦1）-260成就点"),
        (133144, "羊小咩（心悦2-3）-260成就点"),
        (133147, "羊小咩（心悦4-5）-260成就点"),
        (133148, "牛小哞（心悦1）-260成就点"),
        (133149, "牛小哞（心悦2-3）-260成就点"),
        (133150, "牛小哞（心悦4-5）-260成就点"),
        (133151, "弓小弦（心悦1）-260成就点"),
        (133152, "弓小弦（心悦2-3）-260成就点"),
        (133153, "弓小弦（心悦4-5）-260成就点"),
        (133154, "甜小鱼（心悦1）-360成就点"),
        (133155, "甜小鱼（心悦2-3）-360成就点"),
        (133156, "甜小鱼（心悦4-5）-360成就点"),
        (133157, "星小双（心悦1）-260成就点"),
        (133158, "星小双（心悦2-3）-260成就点"),
        (133159, "星小双（心悦4-5）-260成就点"),
        (133160, "水小瓶（心悦1）-260成就点"),
        (133161, "水小瓶（心悦2-3）-260成就点"),
        (133162, "水小瓶（心悦4-5）-260成就点"),
        gen_fake_default_item_with_decrease_minus_id(" 专属称号"),
        (133163, "最强战王（心悦1）-260成就点"),
        (133164, "最强战皇（心悦2-3）-260成就点"),
        (133165, "最强战神（心悦4-5）-260成就点"),
    ]

    # 记录下已有的配置的信息，方便去重
    all_item_keys = set()
    for item in cfg.xinyue_operations_v2:
        all_item_keys.add(item.unique_key())

    # 将不存在的部分添加到配置后面
    for iFlowId, sFlowName in default_items:
        item = XinYueOperationConfig()
        item.iFlowId = iFlowId
        item.sFlowName = sFlowName
        item.count = 0

        key = item.unique_key()
        if key in all_item_keys:
            # 如果配置文件中的对应条目的名字与这里不一样，则改为这里的，这样偶尔填错了名字，也可以在后续通过代码内修正为正确的名字
            item_cfg_from_config_file = cfg.get_xinyue_exchange_item_by_unique_key(key)
            if item_cfg_from_config_file is not None and item_cfg_from_config_file.sFlowName != item.sFlowName:
                item_cfg_from_config_file.sFlowName = item.sFlowName

            continue
        all_item_keys.add(key)

        cfg.xinyue_operations_v2.append(item)

    if remove_fake_id_items:
        # 移除仅用于展示的虚假条目（如实际保存的时候）
        cfg.xinyue_operations_v2 = [item for item in cfg.xinyue_operations_v2 if not is_fake_id_for_display(item)]

    _sort_xinyue_exchange_items(cfg, default_items)


def _sort_xinyue_exchange_items(cfg: AccountConfig, default_items: list[tuple[int, str]]):
    # 调整下配置的顺序，使其更加直观
    config_file_flow_id_to_index: dict[int, int] = {}
    for idx, item in enumerate(cfg.xinyue_operations_v2):
        config_file_flow_id_to_index[item.iFlowId] = idx

    default_flow_id_to_index: dict[int, int] = {}
    for idx, info in enumerate(default_items):
        iFlowId, sFlowName = info

        default_flow_id_to_index[iFlowId] = idx

    # 默认是升序，从小到大。cmp函数负数表示左边的较小，正数则表示右边的较小，而较小的会排在前面
    def cmp_func(left: XinYueOperationConfig, right: XinYueOperationConfig) -> int:
        # 排序顺序优先级如下
        if left.count > 0 and right.count > 0:
            # 两者配置了兑换次数的，则按照当前配置文件中的顺序（这里不需要9999，但为了安全起见，也放着）
            return config_file_flow_id_to_index.get(left.iFlowId, 9999) - config_file_flow_id_to_index.get(
                right.iFlowId, 9999
            )
        elif left.count > 0:
            # 只有左边配置了兑换次数的，优先左边
            return -1
        elif right.count > 0:
            # 只有右边配置了兑换次数的，优先右边
            return 1
        else:
            # 两者都未配置兑换次数，则按照默认配置的顺序（若其中一个不在其中，如设置了周常月常那几个，则对应条目排在后面（也就是给一个很大的值9999））
            return default_flow_id_to_index.get(left.iFlowId, 9999) - default_flow_id_to_index.get(
                right.iFlowId, 9999
            )

    cfg.xinyue_operations_v2.sort(key=functools.cmp_to_key(cmp_func))


def fill_default_xinyue_app_operations(cfg: AccountConfig):
    all_operations = set()
    for operation in cfg.xinyue_app_operations:
        all_operations.add(operation.name)

    # 特殊处理下心悦app兑换，若相应配置不存在，咋加上默认不领取的配置，确保界面显示出来
    default_operations = [
        ("兑换复活币", ""),
        ("兑换雷米", ""),
        ("兑换霸王契约", ""),
    ]
    for name, encrypted_raw_http_body in default_operations:
        operation = XinYueAppOperationConfig()
        operation.name = name
        # 空字符串会让下次 ConfigInterface 反序列化时在 hxd_hex_str_to_hex_list 里 eval("[0x]") 报语法错误，统一用空数组表示未配置
        operation.encrypted_raw_http_body = [] if encrypted_raw_http_body == "" else encrypted_raw_http_body

        if operation.name in all_operations:
            continue

        cfg.xinyue_app_operations.append(operation)


def fill_default_chronicle_exchange_items(cfg: DnfHelperInfoConfig):
    sLBcode_to_item: dict[str, DnfHelperChronicleExchangeItemConfig] = {}
    for item in cfg.chronicle_exchange_items:
        sLBcode_to_item[item.sLbcode] = item

    # 特殊处理下编年史兑换，若相应配置不存在，则加上默认不领取的配置，确保界面显示出来
    db = DnfHelperChronicleExchangeListDB().load()
    for gift in db.exchange_list.gifts:
        if gift.sLbcode in sLBcode_to_item:
            # 同步下除count外的其他信息
            sLBcode_to_item[gift.sLbcode].sync_everything_except_code_and_count(gift)
            continue

        # 未配置该道具，添加默认的空值，确保显示出来
        item = DnfHelperChronicleExchangeItemConfig()
        item.sLbcode = gift.sLbcode
        item.count = 0
        item.sync_everything_except_code_and_count(gift)
        cfg.chronicle_exchange_items.append(item)

    # 排下序，已设置了兑换次数的放到前面
    cfg.move_exchange_item_to_front()


def fill_default_comic_exchange_items(cfg: ComicConfig):
    # 特殊处理下，若相应配置不存在，则加上默认不领取的配置，确保界面显示出来，方便用户进行配置
    default_items: list[tuple[int, str, int]] = [
        (1, "黑钻15天", 20),
        (2, "黑钻7天", 10),
        (3, "黑钻3天", 6),
        (4, "灿烂的徽章神秘礼盒", 6),
        (5, "升级券(Lv50~109)", 5),
        (6, "抗疲劳药（10点）", 4),
        (7, "华丽的徽章神秘礼盒", 4),
        (8, "凯丽的强化器", 2),
        (9, "顶级灵药组合包", 2),
        (10, "宠物饲料礼袋(20个)", 2),
        (11, "抗疲劳秘药(5点)", 2),
        (12, "镶嵌栏开启装置", 1),
        (13, "神秘契约礼包(1天)", 1),
    ]

    # 记录下已有的配置的信息，方便去重
    all_item_keys = set()
    for item in cfg.exchange_items:
        all_item_keys.add(item.index)

    # 将不存在的部分添加到配置后面
    for index, name, need_star in default_items:
        item = ComicExchangeItemConfig()
        item.index = index
        item.name = name
        item.need_star = need_star
        item.count = 0

        if index in all_item_keys:
            # 如果配置文件中的对应条目的名字与这里不一样，则改为这里的，这样偶尔填错了名字，也可以在后续通过代码内修正为正确的名字
            item_cfg_from_config_file = cfg.get_exchange_item_by_index(index)
            if item_cfg_from_config_file is not None and item_cfg_from_config_file.name != item.name:
                item_cfg_from_config_file.name = item.name

            continue
        all_item_keys.add(index)

        cfg.exchange_items.append(item)

    # 排下序，已设置了兑换次数的放到前面
    cfg.move_exchange_item_to_front()
