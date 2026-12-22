"""Measure learning on a fresh disposable Rime profile, without selecting whole terms."""
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from pypinyin import lazy_pinyin


PREFIXES = "青竹 云峰 星海 蓝湾 山海 松林 春江 秋月 北辰 北海 星辰 金桥".split()
HEADS = """
图书馆 音乐厅 研究中心 量子材料实验室 科学技术委员会 人工智能研究院 科技有限公司
生物技术有限公司 物理研究所 智慧交通联合实验室 大数据管理中心 计算机科学与技术学院
""".split()
TERMS = """
中华人民共和国 中华人民共和国国务院 全国人民代表大会常务委员会 中国人民政治协商会议
中国人民银行 中国科学院物理研究所 中国科学技术大学 北京大学医学部 北京协和医院
北京首都国际机场 上海虹桥火车站 中国国家博物馆 黑龙江省哈尔滨市 深圳证券交易所
北京地铁一号线 城乡居民基本医疗保险 个人所得税专项附加扣除 居民身份证 高速铁路客运站
高速公路服务区 新能源汽车充电站 无线局域网 路由器管理系统 计算机操作系统
人工智能大模型 中央处理器 自然语言处理 计算机辅助设计 机器学习算法 互联网信息服务
脑机接口技术 高性能计算集群 凝聚态物理学 超导量子计算机 量子力学 基因组测序技术
高温超导材料 二维半导体材料 自动驾驶汽车 常务委员会 工作日程安排 固态硬盘驱动器
电子邮件地址 智能手机操作系统 北斗卫星导航系统 可再生能源 高等教育出版社
移动通信基站
""".split()
SENTENCES = """
我今天想去超市买东西 你明天有时间吗 今天晚上我们一起吃饭 今天下班以后我去医院
我已经收到你的消息 我喜欢吃苹果 这个周末我们一起去公园 他现在正在开会
你可以帮我查一下吗 明天我再给你打电话 我刚刚买了一部手机 我们都非常喜欢这个地方
我想看一下明天的天气 我在北京读大学 老师今天没来上课 我去给你买一杯咖啡
北京今天有点冷 我们下午在图书馆学习 这台电脑需要重新启动 他去了一个很远的地方
下雨了我们回家吧 我的手机快没电了 你喜欢什么颜色 请把这份文件发给我 张老师今天开会
晚上吃什么 今天天气很好 我想买一辆自行车 明天要去看电影 今天下午我们三点出发
买完菜就回家 一起去吃饭吧 我在家 我们见面吧 天气很好 我马上到 我在路上 我去上班
我们去学校 你说得对
""".split()
MORE_SENTENCES = """
我明天去北京出差 现在外面下雨了 请把文件发到邮箱 这个地方很漂亮 天气越来越热了
他下班去了超市 朋友今天在图书馆看书 我已经回到家了 我们一起去学校吃饭
这个问题我还没有想好 你最近工作怎么样 我今天去超市买苹果 老师今天没去学校
下午我们去图书馆 这个东西好不好用 我们晚上还要开会 请打开窗户 北京今天有雨
我想了解一下 明天上午有课 早上我没吃饭 下班以后再说吧 这个消息是真的吗
今天下午要开会
""".split()

COMPOUNDS = """
中国人民解放军 中国农业银行 北京师范大学 中国工程院 中国社会科学院 北京航空航天大学 国际奥林匹克委员会 世界卫生组织
北京大兴国际机场 广州南站 杭州西湖 西安交通大学 重庆市人民政府 南京长江大桥 长江三角洲 珠穆朗玛峰
居民户口簿 社会保障卡 基本养老保险 医疗保险缴费记录 住房公积金管理中心 无犯罪记录证明 营业执照 中小学生健康体检
空气净化器 电动自行车 扫地机器人 全自动洗衣机 微波炉加热器 矿泉水瓶 不锈钢保温杯 家用电冰箱
软件下载中心 智能语音识别 远程桌面连接 电子商务平台 图形用户界面 信息管理系统 开源软件基金会 智能网联汽车
分子动力学模拟 固体物理学 拓扑绝缘体 密度泛函理论 有限元分析 电子显微镜 同步辐射光源 太阳能发电站
大闸蟹 红烧牛肉面 西红柿炒鸡蛋 宫保鸡丁 麻辣香锅 海鲜炒饭 青椒土豆丝 鲜榨橙汁
一心一意 不可思议 一如既往 举一反三 水到渠成 实事求是 百闻不如一见 画蛇添足
""".split()
EVERYDAY = """
我晚上打算在家做饭 今天早晨有点起雾 他昨天买了两斤苹果 请你帮忙关一下门 现在几点了 你等会儿给我回个电话 今天中午他们不回家 你吃过晚饭了吗
我今天又迟到了 他住在医院旁边 我们明天去学校开会 那本书在桌子上 我想看看这个多少钱 这件衣服很合适 这辆自行车是谁的 房间有些冷
天气预报说明天有雪 窗户已经关好了 我从北京回来了 我下午有两节课 他正在图书馆里看书 他在单位上班 我很快就到家了 昨天的电影太好看了
电池快用完了 我们星期一再见 这个菜做得很好 我不喜欢喝牛奶 这样做可以吗 他还没有到家 她今天要去医院 我在路口等你
老师在办公室吃饭 她刚刚出门 我今天没有带伞 上班路上堵车了 你明天早上来吗 我们准备走了 他平时不喝酒 这是我的新电脑
""".split()


# Sentences with little or no evidence from pronouns and final particles.
BOUNDARIES = """
老师教数学 学生今天在图书馆学习 北京和上海 北京到上海 明天去北京 会议结束
北京机场多少钱 北京开会 北京下雨 推荐北京全聚德 饭店今天开门吗 我明天去北京天健宾馆开会
老师去北京开会 北京天气很好 北京今天会下雨吗 这个房间很大
家人迁回杭州 工厂迁回武汉
""".split()


def corpus(group, archive, sample, *args):
    """Draw evaluation data only. The index builder never imports this module."""
    with ZipFile(archive) as z:
        dialogs = json.loads(z.read("test.json"))
    names = sorted({value for dialog in dialogs.values() for m in dialog["messages"]
                    for act, domain, field, value in m["dialog_act"]
                    if act == "Inform" and field == "名称" and domain in {"景点", "餐馆", "酒店"}
                    and re.fullmatch("[一-龥]{5,}", value)})
    rows = (line.split("\t") for line in Path(sample).read_text().splitlines())
    sentences = [text for _, text, kind in rows
                 if kind == "sentence" and re.search("[我你他她吗呢]", text)]
    if group == "crosswoz":
        return names, sentences, args

    other, *cmd = args
    seen = set(names + sentences)
    terms = set()
    with ZipFile(other) as z:
        for row in z.read("dev.json").splitlines():
            if not row.strip():
                continue
            for kind, entries in json.loads(row)["label"].items():
                for word in entries:
                    if word in seen:
                        continue
                    if group == "people":
                        if kind == "name" and re.fullmatch("[一-龥]{2,4}", word):
                            terms.add(word)
                    elif re.fullmatch("[一-龥]{5,}", word):
                        terms.add(word)
    terms = sorted(terms, key=lambda word: sha256(word.encode()).digest())
    return (terms if group == "people" else terms[:300]), [], cmd


def replay(cmd, rows):
    proc = subprocess.run([*cmd, "--learn"], text=True, input="\n".join(rows) + "\n",
                          capture_output=True, check=True)
    if any(not line.startswith("librime ") for line in proc.stderr.splitlines()):
        raise RuntimeError(proc.stderr)
    return [row.split("\t") for row in proc.stdout.splitlines()]


def export_words(manager, user):
    with TemporaryDirectory(dir=user) as tmp:
        dump = Path(tmp) / "entries.tsv"
        subprocess.run([manager, "-e", "rime_ice", dump], cwd=user, check=True)
        rows = dump.read_text().splitlines()
    words = set()
    tick = None
    for line in rows:
        if line.startswith("#@/tick\t"):
            tick = int(line.split("\t")[1])
        elif line and not line.startswith("#"):
            text, code, count = line.split("\t")
            if int(count) > 0:
                words.add((text, code))
    if tick is None:
        raise RuntimeError("Missing user dictionary counter")
    return words, tick


def supplement(manager, user, cmd, retry, term_set):
    """Check failed selections separately without changing the original sample."""
    stream, again = [], []
    for text, sounds in retry:
        stream.append("{BackSpace}")
        for ch, sound in zip(text, sounds, strict=True):
            stream.append(f"{sound}\t{ch}\tselect_all")
        stream.append("{Return}")
        if text in term_set:
            initials = "".join(s[0] for s in sounds)
            again.append(f"{initials}\t{text}\tpeek")

    results = iter(replay(cmd, stream))
    changed, deep = 0, 0
    for text, sounds in retry:
        for ch, old, new in zip(text, lazy_pinyin(text), sounds, strict=True):
            op, rank, ok = next(results)
            if op != "select_all" or ok != "1":
                raise RuntimeError(f"Cannot commit {ch} by {new} in {text}")
            changed += old != new
            deep += int(rank) > 60
    if next(results, None) is not None:
        raise RuntimeError("Unexpected extra selections")
    later = replay(cmd, again) if again else []
    words, _ = export_words(manager, user)
    texts = {word for word, _ in words}
    for text, sounds in retry:
        if text in term_set:
            if (text, " ".join(sounds)) not in words:
                raise RuntimeError(f"Missing supplementary entry or wrong reading for {text}")
        elif text in texts:
            raise RuntimeError(f"Unexpected supplementary sentence entry for {text}")
    if len(later) != len(again) or any(row[0] != "peek" for row in later):
        raise RuntimeError("Incomplete supplementary recall check")
    off_page = [task.split("\t")[1] for task, row in zip(again, later, strict=True)
                if not 0 < int(row[1]) <= 10]
    if off_page:
        raise RuntimeError(f"重启后简拼不在首页 {off_page}")
    recalled = len(later)
    controls = len(retry) - len(again)
    print(f"另测 {len(retry)} 项，改用单字读音 {changed} 次，翻过前 60 位 {deep} 次。"
          f"补测词条及读音核对通过 {len(again)} 个，重启简拼首页 {recalled} 个。"
          + (f"整句误学 0/{controls}。" if controls else ""))


def main(manager, group, *cmd):
    user = Path(cmd[-2])
    if (not user.is_absolute() or not (user / "build/rime_ice.schema.yaml").is_file()
            or any((user / p).exists() for p in (".git", "installation.yaml", "rime_ice.userdb"))):
        raise ValueError("Expected an unused disposable profile")
    public = group in ("crosswoz", "cluener", "people")
    if public:
        terms, sentences, cmd = corpus(group, *cmd)
    else:
        terms, sentences = {
            "names": ([p + h for h in HEADS for p in PREFIXES], SENTENCES),
            "terms": (TERMS, MORE_SENTENCES),
            "compounds": (COMPOUNDS, EVERYDAY),
            "boundaries": (["高志远", "王小明", "北京亚奥国际酒店"], BOUNDARIES),
        }[group]
    term_set = set(terms)
    if not term_set or not term_set.isdisjoint(sentences):
        raise ValueError("Invalid terms or overlapping controls")
    stream, again = [], []
    for text in terms + sentences:
        sounds = lazy_pinyin(text)
        stream.append("{BackSpace}")
        for ch, syllable in zip(text, sounds, strict=True):
            stream.append(f"{syllable}\t{ch}\tselect")
        initials = "".join(s[0] for s in sounds)
        mixed = "".join(s if i % 3 == 0 else s[0] for i, s in enumerate(sounds))
        again.append(f"{initials}\t{text}\tpeek")
        stream.extend(("{Return}", again[-1], f"{mixed}\t{text}\tpeek"))

    results = iter(replay(cmd, stream))
    persisted = replay(cmd, again)
    words, tick = export_words(manager, user)
    entries = {text for text, _ in words}
    retry, missing, off_page = [], [], []
    hits = [0, 0, 0]
    learned, false_positives, commits = 0, [], 0
    complete = [0, 0]
    for text, later in zip(terms + sentences, persisted, strict=True):
        valid = True
        sounds = lazy_pinyin(text)
        for index, ch in enumerate(text):
            op, _, ok = next(results)
            if op != "select" or ok not in ("0", "1") or (not public and ok != "1"):
                raise RuntimeError(f"Cannot commit {ch} in {text}")
            commits += int(ok)
            if ok != "1":
                valid = False
                sounds[index] = lazy_pinyin(ch)[0]
        queries = next(results), next(results), later
        if any(row[0] != "peek" for row in queries):
            raise RuntimeError(f"Unexpected operation in {text}")
        # Some automatic readings or rare characters are absent from the
        # first 60 candidates. Report coverage separately, never as successes.
        if not valid:
            retry.append((text, sounds))
            continue
        if text in term_set:
            complete[0] += 1
            for i, row in enumerate(queries):
                hits[i] += 0 < int(row[1]) <= 2
            if not 0 < int(later[1]) <= 10:
                off_page.append(text)
            if (text, " ".join(sounds)) in words:
                learned += 1
            else:
                missing.append(text)
        else:
            complete[1] += 1
            if text in entries:
                false_positives.append(text)

    if not complete[0] or (sentences and not complete[1]):
        raise RuntimeError("No complete replay for a requested category")
    if next(results, None) is not None or tick < commits + learned:
        raise RuntimeError("Unexpected replay length or user dictionary counter")
    print(f"{group} · 逐字上屏 {commits} 次，学习计数 {tick}。"
          f"完整上屏 {complete[0]}/{len(terms)} 个词，前两位命中量为简拼 {hits[0]}、混拼 {hits[1]}、"
          f"重启后简拼 {hits[2]}。重启简拼首页 {complete[0] - len(off_page)}，整词及读音入库 {learned}。"
          + (f"整句完整上屏 {complete[1]}/{len(sentences)}，整句入库 {len(false_positives)}。"
             if sentences else ""))
    if missing or false_positives or off_page:
        raise RuntimeError(f"漏学或读音不符 {missing}，整句误学 {false_positives}，重启后简拼不在首页 {off_page}")
    if retry:
        supplement(manager, user, cmd, retry, term_set)
    if public:
        print(f"{group} · 含补测共核对 {len(terms)} 个词，{len(sentences)} 条对话，漏学 0。")
    if group == "boundaries":
        embedded = {"北京全聚德", "北京天健宾馆"}
        if not embedded.issubset(entries):
            raise RuntimeError("Clause boundaries or embedded names failed")


if __name__ == "__main__":
    main(*sys.argv[1:])
