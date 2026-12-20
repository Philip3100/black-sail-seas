function runAudit(){
 const out=[];const add=(n,pass,d)=>out.push({name:n,pass:!!pass,detail:d});
 const rng=PRNG(seedFor('audit'));
 const A=buildSide(makeCrew(12,'self'),12,1.3,70,6),B=makeEnemy(0,rng,false);
 const seed=seedFor('repeat-1');
 /* v55：重伤时间戳 hurtAt=Date.now() 跨毫秒会变，比对前剥离（修跨毫秒 flake） */
 const norm=r=>{const c=JSON.parse(JSON.stringify(r));
  ['A','B'].forEach(k=>c.S[k].roster.forEach(u=>{delete u.hurtAt;}));return JSON.stringify(c);};
 const first=norm(resolveBattle(A,B,0,seed));
 let same=true;for(let i=0;i<1000;i++)if(norm(resolveBattle(A,B,0,seed))!==first){same=false;break;}
 add('E · 同 seed 1000 次重算逐结果一致',same,'首轮 '+JSON.parse(first).ticks+' tick，seed '+seed);
 const ships=[{id:'self',crew:makeCrew(12,'self'),shipF:1.3,morale:70,maneuver:6},
              {id:'ally1',crew:makeCrew(10,'ally1'),shipF:1.1,morale:65,maneuver:5},
              {id:'ally2',crew:makeCrew(9,'ally2'),shipF:1.0,morale:62,maneuver:5,deserted:true}];
 const fl=aggregateFleet(ships,B,0,seedFor('fleet'));
 add('修复 1 · 指挥衰减进回合数',fl.eff<fl.rosterSize,'名册 '+fl.rosterSize+' → 有效 '+fl.eff.toFixed(2));
 add('修复 2 · 0 tick 不进分账且无 NaN',JSON.stringify(resolveBattle(buildSide(makeCrew(12,'self'),12,1.3,70,1),B,0,seedFor('retreat'))).indexOf('NaN')<0&&(fl.splits||[]).every(s=>Number.isFinite(s.loot)),'分母为 0 时均分 1/n');
 add('修复 3 · 脱队仍承担通缉份额',fl.splits&&fl.splits[2]&&fl.splits[2].bounty>0&&fl.splits[2].loot===0,'脱队者战利品 0，通缉 '+fl.splits[2].bounty.toFixed(2));
 add('修复 4 · 联合机动可用',Number.isFinite(fl.S.A.maneuver)&&fl.S.A.maneuver>0,'联合机动 '+fl.S.A.maneuver.toFixed(2));
 add('F · 船队战利品总额封顶 900',fl.splits&&fl.splits.reduce((a,s)=>a+s.loot,0)<=CFG.LOOT_CAP+.01,'分账合计 '+fl.splits.reduce((a,s)=>a+s.loot,0).toFixed(1));
 add('修复 6 · 粮食是唯一军粮，无独立补给包',PRICE['补给包']===undefined&&CFG.FOOD_PER_SUPPLY===undefined&&GOODS.indexOf('粮食')>=0,'买粮 / 卖粮 / 出航吃粮共用同一货舱数量');
 add('修复 8 · 无一键回满',CFG.ONE_CLICK_RESTORE===false,'仅船坞 / 酒馆 / 市场买粮三个独立 sink');
 add('边界 · 海况不进 sea_factor 战斗表',typeof WX_T[0]==='number'&&SEA_TABLE[0][0][0]>0,'海况只作用航行层');
 add('修复 5/7 · 0.92 上界适用所有编队形态',CFG.WIN_CAP===.92,'同一上界，阶段 18 跑 A–J 全套');
 const prices=PORTS.map(p=>priceOf(p,'木材',rng));
 add('A/B · 物价与军粮闭环可验算',prices.every(v=>v>0)&&SEA_COST[0]>0,'木材四港 '+prices.join(' / '));
 const locs=makeLocals('黑帆港');
 add('H1 · 同地点作用域',locs.every(m=>m.place==='黑帆港')&&locs.map(m=>m.place).indexOf('皇家港')<0,'2 名 NPC 与玩家同地点');
 const lob={leader:'self',dest:'渔村港',members:[{id:'self',place:'黑帆港',gold:600,cargo:{'木材':1},ready:true}].concat(locs.map(m=>({...m,ready:false})))};
 add('H2 · 全员 ready 才可出发',!canDepart(lob,'黑帆港')&&canDepart({...lob,members:lob.members.map(m=>({...m,ready:true}))},'黑帆港'),'未准备禁用；全员准备放行');
 add('H3 · 经济不合并',economyIsolated(lob),'无队伍货币、无共享货舱、无统一采购');
 add('H4 · 出发快照恒定',(()=>{const snap=JSON.stringify(lob.members.map(m=>m.cargo));const probe={...lob,members:lob.members.map(m=>({...m,cargo:{...m.cargo}}))};probe.members[1].cargo['木材']=99;return snap===JSON.stringify(lob.members.map(m=>m.cargo))&&probe.members[1].cargo['木材']===99;})(),'出发瞬间 freeze');
 const fleetN=fleetSize(lob);
 add('H5 · 兵力合并但指挥衰减生效',fleetN===3&&fl.eff<fl.rosterSize&&navyIntercept(fleetN)<CFG.NAVY_BASE,'3 船；名册 '+fl.rosterSize+' → 有效 '+fl.eff.toFixed(2)+'；海军拦截率 '+navyIntercept(fleetN).toFixed(3));
 const ch=[{idx:0},{idx:1}];const c1=foodCost(ch,[0,0],{speed:7});
 add('I1 · 组队不改游戏时长与耗粮',c1.mins>0&&c1.food===foodCost(ch,[0,0],{speed:7}).food&&foodCost.toString().indexOf('FLEET_TIME')<0,'mins '+c1.mins+' / 耗粮 '+c1.food+' 份');
 add('I2 · 删除快进：统一一倍速 90 秒',VOYAGE_SEC===90&&voyageSec()===90&&voyageWindow()===90&&typeof setFast==='undefined'&&typeof fastCycle==='undefined'&&document.querySelector('[data-act="fastCycle"]')===null&&S.fast===undefined,'固定 '+VOYAGE_SEC+'s / 无 ×2 ×4 档');
 add('I3 · 组队不缩短相遇窗口，只合并兵力/降低拦截',fleetTimeFactor(3)===1&&realWait(c1.mins,1,3)===realWait(c1.mins,1,1)&&navyIntercept(3)<CFG.NAVY_BASE,'3 船与单人同为 '+realWait(c1.mins,1,1).toFixed(2)+'s');
 const sen=jailSentence(45),R=ransomCost(sen),F=friendRansom(sen);
 add('J1 · 三路径成本可换算',sen===jailSentence(45)&&R===ransomCost(sen)&&F===friendRansom(sen)&&sen>CFG.JAIL_BASE,'通缉 45 → 刑期 '+sen+'s / 自赎 '+R+' / 友赎 '+F);
 add('J6 · 刑期随通缉单调上升且封顶',jailSentence(100)>jailSentence(45)&&jailSentence(9999)===CFG.JAIL_CAP&&CFG.JAIL_BOUNTY>0,'通缉 45 → '+jailSentence(45)+'s，100 → '+jailSentence(100)+'s，封顶 '+CFG.JAIL_CAP+'s');
 add('J7 · 通缉驱动海军风险，服刑洗白，每日衰减',CFG.WANTED_NAVY>0&&CFG.WANTED_CLEAR>0&&CFG.WANTED_DECAY>0&&CFG.REP_DECAY>0,'拦截 ×'+(1+CFG.WANTED_NAVY*45).toFixed(2)+'（通缉 45）/ 服刑 −'+CFG.WANTED_CLEAR+' / 每日 −'+CFG.WANTED_DECAY);
 let r=sen;for(let i=0;i<50;i++)r=tunnelClick(r);
 add('J2 · 刑期硬下限 15 秒不可突破',r===CFG.JAIL_FLOOR&&!isNavyDefeat('敌船',{kind:'战败'}),'连点 50 次后 '+r+'s');
 add('J3 · 仅海军巡逻战败入狱',isNavyDefeat('海军巡逻',{kind:'战败'})&&!isNavyDefeat('海军巡逻',{kind:'大胜'}),'海军 + 战败双条件');
 add('J4 · 赎金为 sink',CFG.RANSOM_PER_SEC>0&&F<R&&CFG.FRIEND_DISCOUNT<1,'友赎折扣是社交钩子，金币销毁');
 add('J5 · 点击冷却与刑期下限同时存在',CFG.TUNNEL_CD>0&&CFG.JAIL_FLOOR>0&&CFG.TUNNEL_SEC===5,'0.8s 冷却 + 15s 下限 + 5s/次');
 /* 页面层 */
 add('K1 · 体力是出航硬门槛且随时间恢复',CFG.STA_SAIL>0&&CFG.STA_REGEN_SEC>0&&staCost(3,3)>staCost(0,0),'远洋风暴 '+staCost(3,3)+' > 近海平静 '+staCost(0,0));
 add('K2 · 修船纯金币，木材折价进工价',GOODS.indexOf('木材')>=0&&CFG.REPAIR_WOOD>0&&
   PRICE['补给包']===undefined&&PRICE['木材']!==undefined&&typeof repairCost==='function'&&
   repairCost('东方商港')>repairCost('渔村港'),'按本港买价折现，木材仍是同一种货');
 add('K3 · 饮酒只回士气 / 歇脚 200 金回满体力并治全部重伤',CFG.DRINK_MORALE>0&&CFG.REST_GOLD===200&&CFG.STA_REST===CFG.STA_MAX&&CFG.DRINK_GOLD>0,
  '饮酒 +'+CFG.DRINK_MORALE+' 士气 / 歇脚 −'+CFG.REST_GOLD+' 金 → 体力回满 '+CFG.STA_MAX+'；伤员 +'+CFG.REST_WOUND+' 金/人');
 add('K4 · 打工不限次数，但歇脚换体力必亏、回复 10 秒 +1',CFG.WORK_GOLD*Math.floor(CFG.STA_REST/CFG.WORK_STA)<CFG.REST_GOLD&&CFG.WORK_DAILY===undefined&&CFG.WORK_STA===25&&CFG.STA_REGEN_SEC===10&&CFG.WORK_STA>=CFG.STA_SAIL&&CFG.WORK_GOLD<CFG.LOOT_CAP/4,
  '歇脚 −'+CFG.REST_GOLD+' 金回满 '+CFG.STA_REST+' 体力，最多打 '+Math.floor(CFG.STA_REST/CFG.WORK_STA)+' 工 = '+(CFG.WORK_GOLD*Math.floor(CFG.STA_REST/CFG.WORK_STA))+' 金；工钱 '+CFG.WORK_GOLD+' 金，'+CFG.STA_REGEN_SEC+' 秒回 1 点');
 add('K7 · 船长舱常驻兵力，明细含有效兵力',document.querySelector('#hud [data-r="crew"]')!==null&&typeof fleetEff==='function'&&fleetEff()>0,'常驻兵力 + 名册/有效兵力明细');
 add('K5 · 海上事件池含小艇 / 商队，同航线相遇是保底事件',EV_TYPES.indexOf('pirate')>=0&&EV_TYPES.indexOf('merchant')>=0&&EV_TYPES.indexOf('fellow')<0&&EV_TYPES.length>=12&&['derelict','whales','wreck','signal','albatross','isle'].every(t=>EV_TYPES.indexOf(t)>=0)&&typeof routeMates==='function'&&makeVoyageEvents.toString().indexOf("'meet'")>=0,EV_TYPES.length+' 类随机事件 + 必遇卡');
 add('K6 · V98 事件卡人数 = 实际生成敌兵数（v98SkirmishFoe，随档 3–46 人）',typeof skirmishSize==='undefined'&&typeof v98SkirmishFoe==='function'&&typeof eventCard==='function'&&
   eventCard.toString().indexOf('v98SkirmishFoe(ev).roster.length')>=0&&eventCard.toString().indexOf('skirmishSize')<0,
   '海盗小艇 / 商队标题直接取本卡敌兵 roster.length；旧固定 4 / 8 人作废');
 add('P1 · 8 屏各绑一张竖版场景贴图 / 商业街纯 CSS 无背景板 / 港口页按当前港换图',Object.keys(SCENES).length===9&&Object.keys(SCENES).filter(k=>k!=='street').every(k=>/_bg\.webp$/.test(SCENES[k].bg))&&SCENES.street&&SCENES.street.bg===''&&Object.keys(PORT_BG).length===4,'8 张场景 WebP 贴图 + 纯 CSS 商业街 + 4 港独立贴图');
 add('P2 · 贴图内框对位 / 铜章切场景 / 多层背景回退',FRAMES.art.length===4&&FRAMES.big.length===4&&FRAMES.btns.length===2&&typeof CSS_MULTILAYER==='string','插画舞台 / 大面板框 / 2 按钮框 + 渐变兜底');
 /* v14 页面层 */
 add('L1 · 船队事件决策权只在队长（队员视角被拦截）',(()=>{const bak=S.lobby;S.lobby={leader:'self',view:'mate',members:[{id:'self'}]};const r=isFleetLeader()===false;S.lobby={leader:'self',view:'leader',members:[{id:'self'}]};const r2=isFleetLeader()===true;S.lobby=bak;return r&&r2;})(),'vevent 前置校验 isFleetLeader()');
 add('L2 · 长航程随机事件均值更高且数量浮动（不固定 8 件）',CFG.EVENT_MAX>=8&&typeof eventCount==='function'&&eventCount(90,'l2a')>=eventCount(30,'l2b'),'90s 均值 '+Math.round(90/CFG.EVENT_BASE_SEC)+' / 30s 均值 '+Math.round(30/CFG.EVENT_BASE_SEC)+'，封顶 '+CFG.EVENT_MAX);
 add('M1 · 战力随兵力/船舰/士气单调上升',(()=>{const a=buildSide(makeCrew(12,'m'),12,1.0,50,4);
  const b=buildSide(makeCrew(12,'m'),12,1.4,50,4),c=buildSide(makeCrew(12,'m'),12,1.0,80,4);
  return combatPower(b,0,'A')>combatPower(a,0,'A')&&combatPower(c,0,'A')>combatPower(a,0,'A');})(),'船舰系数 / 士气系数同向生效');
 add('M2 · 敌方战力≥2倍归零',retreatChance(100,200)===0&&retreatChance(100,201)===0&&CFG.RETREAT_FLOOR===.5,'R≤0.5 → 0%，只能打');
 add('M3 · 势均力敌 50%，我方 2 倍封顶 90%',Math.abs(retreatChance(100,100)-.5)<1e-9&&retreatChance(200,100)===CFG.RETREAT_CAP&&retreatChance(900,100)===CFG.RETREAT_CAP,'50% / 90% 封顶');
 add('M4 · 撤离率随战力比单调不减',(()=>{let last=-1;for(let i=1;i<=40;i++){const p=retreatChance(i*10,100);if(p<last)return false;last=p;}return true;})(),'R 0.1→4.0 全程不降');
 add('M5 · 撤离失败强制开战且不再可逃',CFG.RETREAT_FAIL_MORALE>0&&CFG.PIN_MORALE>0&&typeof foeSide==='function','pinned 状态锁死撤离按钮');
 add('U3 · 4 港直达、无重复栏目、无诸事铜徽',typeof routeTo==='function'&&PORTS.length===4&&routeTo(PORTS[(PORTS.indexOf(S.port)+2)%4]).hops===2&&COPPER.length===7&&COPPER.every(c=>c[0]!=='诸')&&COPPER.some(c=>c[1]==='roster')&&COPPER[6][0]==='街'&&COPPER[6][1]==='street','对角港 2 段直达 / 7 枚铜章含兵力名册与街 / 无诸事');
 add('U1 · 金币常驻右上船长舱窗口，可展开明细',document.getElementById('hud')!==null&&document.querySelector('#hud [data-r="gold"]')!==null&&typeof showHud==='function'&&document.getElementById('resbar')===null,'金币大字 + 体力/粮食 + 点开 7 项明细');
 add('U2 · 酒馆四件事各一个大按键卡',typeof renderTavern==='function'&&typeof openDrawer==='function'&&document.querySelectorAll('#copper').length===1,'招募 / 饮酒 / 休息 / 打工');
 /* v17 巡检：军粮经济 / 兵种树 / 名册 / 战力常驻 */
 add('W1 · 四线耗粮随海况递增且每线不超 4 份',SEA_COST.length===4&&SEA_COST.every((v,i)=>v>0&&v<=4&&(i===0||v>=SEA_COST[i-1])),'近海→远洋 '+SEA_COST.join('/')+' 份粮食');
 add('W2 · 卖价不再二次打折，同港倒卖仍必亏',CFG.SAME_PORT===1&&Math.ceil(PRICE['木材']['黑帆港']*(1+CFG.BUY_LIFT))>Math.floor(PRICE['木材']['黑帆港']*(1-CFG.SELL_DROP)*CFG.SAME_PORT),'买 ×1.15 / 卖 ×0.85，同港必亏');
 /* v55 压高价差后改为全场最大单位毛利口径（当前丝绸 东方→黑帆 约 80 金） */
add('W3 · 全场最大单位毛利远超军粮开销',(()=>{let gain=0;
  for(const g of GOODS)for(const a of PORTS)for(const b of PORTS){
   if(a===b)continue;
   gain=Math.max(gain,Math.floor(PRICE[g][b]*(1-CFG.SELL_DROP))-Math.ceil(PRICE[g][a]*(1+CFG.BUY_LIFT)));
  }
  return gain>40&&gain>SEA_COST[0]*PRICE['粮食']['渔村港']*(1+CFG.BUY_LIFT);
 })(),'全场最大单位毛利 > 军粮开销（压价差后仍成立）');
 add('W4 · 出航直接扣货舱粮食，无点数换算',typeof voyageFood==='function'&&(()=>{const b=S.cargo['粮食'],hv=S.heroes;S.cargo['粮食']=6;S.heroes=[];const a=voyageFood(routeTo('渔村港'));S.cargo['粮食']=b;S.heroes=hv;return a.have===6&&a.need===SEA_COST[0]&&sailTo.toString().indexOf('S.supply')<0;})(),'6 份粮出发扣 '+SEA_COST[0]+' 份；粮不足不再阻断，按缺口掉士气');
 add('W5 · 兵种树 4×5 阶，晋升阈值递增（第五阶留给船长/英雄）',BRANCH_TREE.length===4&&BRANCH_TREE.every(x=>x.length===NORM_MAX)&&CFG.XP_STEP.length===5&&xpNeed(1)<xpNeed(2)&&xpNeed(2)<xpNeed(3)&&xpNeed(3)<xpNeed(4)&&xpNeed(4)<xpNeed(5),'见习→水手→老练→精锐→王牌（普通兵五阶封顶）→传奇');
 add('W6 · 跑商/战斗/冲突都给经验且可晋升',CFG.XP_ARRIVE>0&&CFG.XP_WIN>0&&CFG.XP_SKIRMISH>0&&typeof awardXp==='function'&&typeof promote==='function'&&(()=>{const u=S.crew.find(q=>q.alive&&q.tier<NORM_MAX&&!q.captain&&!q.hero)||S.crew[0];const l0=S.log[0],snap=S.crew.map(q=>[q,q.xp,q.tier]);let r=false;try{awardXp(999,'巡检');r=promotable(u);}finally{snap.forEach(a=>{a[0].xp=a[1];a[0].tier=a[2];});if(S.log[0]!==l0&&S.log[0]&&/巡检/.test(S.log[0].t))S.log.shift();}return r;})(),'经验满 → 名册里点晋升（巡检只读，不改存档）');
 add('W7 · 名册上限随声望增长，招募按兵种招 1 名新兵',typeof crewCap==='function'&&crewCap()>CFG.CREW_CAP_BASE&&RECRUITS.length===4&&RECRUITS.every(r=>r.tier===1)&&RECRUITS.every(r=>r.cost<=55),'声望决定上限 / 4 兵种见习新兵');
 add('W8 · 船长舱常驻战力，明细含综合战力',document.querySelector('#hud [data-r="power"]')!==null&&typeof combatPower==='function'&&Math.round(combatPower(selfSide(),0,'A'))>0,'右上 HUD 直接看综合战力');
 add('W9 · 兵力铜徽点开名册，市场页无重复出航入口',typeof showRoster==='function'&&COPPER.some(c=>c[0]==='兵'&&c[1]==='roster')&&renderMarket.toString().indexOf('出航前往')<0,'第 3 枚「兵」铜徽 / 市场只留各港物价');
 add('W10 · 战斗伤亡按 id 回写名册',typeof syncCrew==='function'&&typeof purge==='function','阵亡/负伤真实可见，招新兵才需补员');
 /* v18 巡检：船体编制 / 声望解锁 / 英雄同伴 */
 add('X1 · 4 级船：声望门槛、价格、编制、英雄位递增',SHIPS.length===4&&SHIPS.every((x,i)=>i===0||(x.rep>SHIPS[i-1].rep&&x.cost>SHIPS[i-1].cost&&x.cap>SHIPS[i-1].cap&&x.heroes>SHIPS[i-1].heroes)),SHIPS.map(x=>x.cap).join('/')+' 人');
 add('X2 · 编制由船体决定，声望只做小幅统御',typeof crewCap==='function'&&typeof shipCap==='function'&&crewCap()>=shipCap(S.ship)&&crewCap()-shipCap(S.ship)<=CFG.REP_CAP_BONUS,'船体 '+shipCap(S.ship)+' + 统御 '+(crewCap()-shipCap(S.ship)));
 add('X3 · 声望解锁 + 金币购买 + 换船',typeof shipUnlocked==='function'&&typeof buyShip==='function'&&typeof switchShip==='function'&&typeof equipShip==='function'&&shipUnlocked(SHIPS[0])===true);
 add('X4 · 船越大战力越高（同兵员）',(()=>{const r=makeCrew(12,'x');return combatPower(buildSide(r,12,shipFactorOf(shipData('galleon')),70,shipData('galleon').speed*.6),0,'A')>combatPower(buildSide(r,12,shipFactorOf(shipData('sloop')),70,shipData('sloop').speed*.6),0,'A');})(),'火炮/护甲/耐久/航速进入船舰系数');
 add('X5 · 船坞页含解锁购船入口',typeof showShips==='function'&&renderDock.toString().indexOf("'ships'")>=0,'修船 + 解锁/购船 两个主按键');
 add('X6 · 英雄各有全队加成且船越大英雄位越多',HEROES.length>=10&&new Set(HEROES.map(h=>h.add)).size>=8&&HEROES.every(h=>h.val>0&&h.txt.indexOf('全队')>=0)&&SHIPS[3].heroes>SHIPS[0].heroes,HEROES.length+' 位 / '+new Set(HEROES.map(h=>h.add)).size+' 类效果');
 add('X7 · 英雄加成进入战力与逐 tick 同源公式',typeof heroBuffs==='function'&&typeof buffedRoster==='function'&&
   unitPower.toString().indexOf('u.buff')>=0&&resolveBattle.toString().indexOf('unitPower(u,sea,k)')>=0&&
   (()=>{const r=makeCrew(12,'x');return combatPower(buildSide(buffedRoster(r),12,1,50,4),0,'A')>=combatPower(buildSide(r,12,1,50,4),0,'A');})());
 add('X8 · 英雄不会永久阵亡，只负伤',typeof syncCrew==='function'&&syncCrew.toString().indexOf('u.hero')>=0);
 add('X9 · 声望可由胜仗积累（解锁新船的成长线）',CFG.REP_WIN_BIG>CFG.REP_WIN_SMALL&&CFG.REP_WIN_SMALL>CFG.REP_WIN_HARD&&CFG.REP_SKIRMISH>0);
 add('X10 · 名册与船长舱显示船体编制、英雄位与全队加成',showRoster.toString().indexOf('英雄位 / 全队加成')>=0&&showHud.toString().indexOf('crewTable()')>=0);
 /* v19 巡检：编制硬上限 / 船长与英雄占额 / 英雄效果 / 顶部铭牌 */
 add('Y1 · 编制硬上限统一由 capOf/capFree 约束',typeof capOf==='function'&&typeof capFree==='function'&&crewCap()===capOf(S)&&recruit.toString().indexOf('capFree()')>=0&&recruitHero.toString().indexOf('capFree()')>=0,'招募与英雄共用同一上限');
 add('Y2 · 零起点：开局只有船长 1 人、金币 0，占 1 个编制名额',(()=>{const st=makeDefaultState();return st.crew.length===1&&st.crew.filter(u=>u.captain).length===1&&aliveCount(st.crew)===1&&st.gold===0&&st.ship.id==='sloop'&&st.cargo['粮食']===24&&st.sta===100&&st.morale===70&&aliveCount(st.crew)<=capOf(st);})(),'船长 1 人 + 0 金 + 单桅船 + 粮 24 份');
 add('Y3 · 船长不会阵亡也不会被清退',syncCrew.toString().indexOf('u.captain')>=0&&purge.toString().indexOf('u.captain')>=0);
 add('Y4 · 英雄占 1 编制 + 1 英雄位',recruitHero.toString().indexOf('S.crew.push')>=0&&recruitHero.toString().indexOf('S.heroes.push')>=0&&typeof crewBreakdown==='function');
 add('Y5 · 换小船超编自动遣散且保留船长英雄',equipShip.toString().indexOf('capOf')>=0&&equipShip.toString().indexOf('u.captain')>=0&&equipShip.toString().indexOf('u.hero')>=0);
 add('Y6 · 顶部铭牌随当前港、不写死黑帆港',typeof renderPortPlate==='function'&&renderPortPlate.toString().indexOf('S.port')>=0&&render.toString().indexOf('renderPortPlate')>=0&&go.toString().indexOf('renderPortPlate')>=0);
 add('Y7 · 10 类英雄效果全部接入真实公式',['supply','sta','retreat','loot','price','daily'].every(k=>(routeInfo.toString()+routeTo.toString()+sell.toString()+buy.toString()+marketPrice.toString()+fight.toString()+decayDaily.toString()+retreat.toString()+renderBattle.toString()).indexOf('heroBuffs().'+k)>=0)&&heroBuffs.toString().indexOf('daily:0')>=0);
 add('Y8 · 撤离加成不破坏「敌方超一倍跑不掉」',retreatChance(100,200,.5)===0&&retreatChance(100,100,.12)>.5&&retreatChance(100,100,.12)<=CFG.RETREAT_CAP);
 add('Y9 · 名册 / 船长舱 / 招募窗口显示编制构成',showRoster.toString().indexOf('编制构成')>=0&&showHud.toString().indexOf('编制构成')>=0&&drawerRecruit.toString().indexOf('编制构成')>=0);
 add('Y10 · 右上 HUD 直接显示 兵力/编制',document.querySelector('#hud [data-r="cap"]')!==null);
 /* v20 巡检：滚动保持 / 阵亡出册 / 战力去公式 / 骑砍式兵力表 */
 add('Z1 · 同页重绘保留滚动位置，切场景归零',typeof captureScroll==='function'&&typeof restoreScroll==='function'&&render.toString().indexOf('captureScroll()')>=0&&render.toString().indexOf('restoreScroll(m)')>=0&&captureScroll.toString().indexOf('_renderPage')>=0,'买卖/招募后列表不回弹');
 add('Z2 · 阵亡水手自动移出名册，无需点清退',syncCrew.toString().indexOf('S.crew=S.crew.filter')>=0&&showRoster.toString().indexOf("'purge'")<0&&migrate.toString().indexOf('alive!==false')>=0,'编制自动腾出，旧存档尸体也清掉');
 add('Z3 · 综合战力只显示数值，不写计算方式',showHud.toString().indexOf('兵力×单兵×船舰×士气×机动')<0&&showRoster.toString().indexOf('兵力×单兵×船舰×士气×机动')<0&&renderBattle.toString().indexOf('战力含兵力')<0&&showHud.toString().indexOf("row('综合战力'")>=0);
 add('Z4 · 骑砍式兵力表明确区分现有兵力与船员编制（组队上限 5 人另在好友列表）',typeof crewTable==='function'&&crewTable().indexOf('现有兵力')>=0&&crewTable().indexOf('船员编制')>=0&&crewTable().indexOf('还可招募')>=0&&document.querySelector('#hud [data-r="crew"]')!==null&&document.querySelector('#hud [data-r="cap"]')!==null&&document.querySelector('#hud .cb1row').textContent.indexOf('/')>=0&&document.querySelector('#hud').textContent.indexOf('队伍上限')<0,'底条「兵 8/13」同格显示 + 名册明细带中文标签 + 分兵种人数');
 /* v21 巡检：固定一倍速 / 同航线必遇 */
 add('AA1 · 无快进档，航程统一一倍速 90 秒（跨 2 段 135 秒）',VOYAGE_SEC===90&&voyageSec()===90&&voyageWindow()===90&&routeTo(PORTS[(PORTS.indexOf(S.port)+1)%4]).sec===90&&routeTo(PORTS[(PORTS.indexOf(S.port)+2)%4]).sec===135&&typeof setFast==='undefined'&&typeof fastCycle==='undefined'&&document.querySelector('[data-act="fastCycle"]')===null,'×1 固定 / 无 ×2 ×4');
 add('AA2 · 同航线判定 = 同海段 + 时间窗重叠',typeof sameRoute==='function'&&sameRoute({segs:[0,1],start:0,at:60000},{segs:[1,2],start:10000,at:70000})===true&&sameRoute({segs:[0],start:0,at:60000},{segs:[2],start:10000,at:70000})===false&&sameRoute({segs:[0],start:0,at:60000},{segs:[0],start:70000,at:120000})===false,'非同段/不重叠都不相遇');
 add('AA3 · 同航线船生成保底相遇卡，不靠随机池',typeof routeMates==='function'&&makeVoyageEvents.toString().indexOf("type:'meet'")>=0&&makeVoyageEvents.toString().indexOf('guaranteed:true')>=0&&EV_TYPES.indexOf('meet')<0&&EV_TYPES.indexOf('fellow')<0,'meet 卡强制插入并按时间排序');
 add('AA4 · 相遇卡有队长决策且事件索引排序后连续',eventCard.toString().indexOf("type==='meet'")>=0&&vevent.toString().indexOf("type==='meet'")>=0&&vevent.toString().indexOf('isFleetLeader()')>=0&&makeVoyageEvents.toString().indexOf('out.forEach((e,i)=>e.i=i)')>=0,'同航线必遇 + 组队只队长点');
 /* v22 巡检：酒馆英雄随机出现 */
 add('AB1 · 酒馆英雄按 港+日+seed 随机且幂等',typeof rollTavernHeroes==='function'&&
   JSON.stringify(rollTavernHeroes('黑帆港',3,120,[],1))===JSON.stringify(rollTavernHeroes('黑帆港',3,120,[],1))&&
   rollTavernHeroes('黑帆港',3,120,[],1).length===CFG.TAVERN_HERO_SLOTS&&
   (()=>{const seen=new Set();for(const p of PORTS)for(let d=1;d<=4;d++)seen.add(JSON.stringify(rollTavernHeroes(p,d,500,[],1)));return seen.size>=6;})(),
   '固定 seed 幂等 / 16 个港日组合刷出多批人');
 add('AB2 · 只从雇得起且未入队的池子里抽，声望决定池子',
   rollTavernHeroes('黑帆港',9,0,[],1).length===1&&
   rollTavernHeroes('黑帆港',9,500,[],1).length===CFG.TAVERN_HERO_SLOTS&&
   rollTavernHeroes('黑帆港',9,500,HEROES.map(h=>h.id),1).length===0&&
   rollTavernHeroes('黑帆港',9,120,[],1).every(id=>HEROES.find(h=>h.id===id).rep<=120),
   '低声望只有 1 位 / 已入队不再刷出');
 add('AB3 · 招募窗口只列本港今日英雄，且必须露面才能招',
   drawerRecruit.toString().indexOf('tavernHeroes(S.port)')>=0&&drawerRecruit.toString().indexOf('for(const hd of HEROES)')<0&&
   recruitHero.toString().indexOf('tavernHeroes(S.port).indexOf(id)<0')>=0&&
   recruitHero.toString().indexOf('filter(x=>x!==id)')>=0,'招走即离店，全池不再常驻');
 add('AB4 · 抵达新港/新一天才刷新，旧存档自动补名单',
   finishArrival.toString().indexOf('refreshTavern(S.port,S.day)')>=0&&
   migrate.toString().indexOf('rollTavernHeroes(st.port')>=0&&
   makeDefaultState.toString().indexOf('rollTavernHeroes(st.port')>=0,'固定 seed 防反复重抽');
 /* v22 巡检：没有游戏内日历，时间就是现实时间 */
 add('AC1 · 日键 = 现实本地日期，不再有虚拟第 N 日',typeof dayKey==='function'&&/^\d{4}-\d{2}-\d{2}$/.test(dayKey())&&
   typeof dateLabel==='function'&&S.day===dayKey()&&S.decayDay===dayKey()&&
   finishArrival.toString().indexOf('S.day++')<0,'S.day = '+S.day);
 add('AC2 · 现实跨天补算：衰减/打工/酒馆一次性结算且有上限',typeof tickRealDay==='function'&&
   tickRealDay.toString().indexOf('REAL_DAY_CAP')>=0&&tickRealDay.toString().indexOf('decayDaily()')>=0&&
   tickRealDay.toString().indexOf('S.tavernHeroes={}')>=0&&
   daysBetween('2026-12-16','2026-12-19')===3&&daysBetween('2026-12-31','2027-01-01')===1&&
   render.toString().indexOf('tickRealDay()')>=0&&finishArrival.toString().indexOf('tickRealDay()')>=0,
   '每现实日最多补 '+CFG.REAL_DAY_CAP+' 日');
 add('AC3 · 物价/酒馆/打工共用现实日键',priceAt.toString().indexOf('day')>=0&&
   makeDefaultState.toString().indexOf('day:dayKey()')>=0&&
   work.toString().indexOf('dayKey()')>=0&&
   ransom.toString().indexOf('friendRansomDay')<0,
   '行情与酒馆名单当天固定，次日随现实日换');
 add('AC4 · 界面不再显示「第 N 日」，改显示现实日期',
   renderPortPlate.toString().indexOf('dateLabel()')>=0&&showHud.toString().indexOf('现实时间')>=0&&
   renderMarket.toString().indexOf('dateLabel()')>=0&&
   (renderPort.toString()+showIntel.toString()+showRoster.toString()+showLog.toString()).indexOf("第 '+S.day")<0);
 /* v23 巡检：没有事件时航行钟也要走 */
 add('AD1 · 航行钟本地 1 秒计时，零网络轮询',typeof armClock==='function'&&typeof clockTick==='function'&&typeof stopClock==='function'&&
   armClock.toString().indexOf('setInterval(clockTick,1000)')>=0&&
   clockTick.toString().indexOf('fetch(')<0&&clockTick.toString().indexOf('XMLHttpRequest')<0&&
   clockTick.toString().indexOf('WebSocket')<0,
   '纯本地 setInterval / 无云读无 RPC');
 add('AD2 · 无事件也逐秒刷新剩余秒数与进度条',clockTick.toString().indexOf('renderSailing()')>=0&&
   clockTick.toString().indexOf('renderPort()')>=0&&clockTick.toString().indexOf('restoreScroll(m)')>=0&&
   renderSailing.toString().indexOf('剩余 ')>=0&&renderSailing.toString().indexOf('vbar')>=0&&
   renderSailing.toString().indexOf('航行钟每秒推进')>=0,
   '平静期每秒重绘，且保留滚动位置');
 add('AD3 · 到点自动抵达，遭遇战不重复结算',clockTick.toString().indexOf('Date.now()>=S.voyage.at')>=0&&
   arrive.toString().indexOf('S.encounter')>=0&&
   armVoyage.toString().indexOf('if(!S.encounter)arrive')>=0&&
   armVoyage.toString().indexOf('armClock()')>=0&&armVoyage.toString().indexOf('stopClock()')>=0,
   '时钟兜底 + armVoyage 接管');
 add('AD4 · 省点守护只在非航行期暂停；现实跨天同步日键',typeof powerGuard==='function'&&
   powerGuard.toString().indexOf('if(!S.voyage)')>=0&&
   tickRealDay.toString().indexOf('S.day=k')>=0&&
   clockTick.toString().indexOf('S.decayDay!==dayKey()')>=0&&
   document.documentElement.innerHTML.indexOf('stopClock();POWER._paused=true;')>=0,
   '航行中不因 90s 空闲停钟');
 /* v24 巡检：兵力名册晋升可点 */
 add('AE1 · 晋升按钮同时带 id 与名册索引',showRoster.toString().indexOf('data-i=')>=0&&
   showRoster.toString().indexOf('S.crew.indexOf(u)')>=0&&
   document.documentElement.innerHTML.indexOf("a==='promote'")>=0&&
   typeof promote==='function','双定位，防 id 丢失/类型不一致');
 add('AE2 · promote 按字符串比较 id，索引兜底，失败原因分四种',
   promote.toString().indexOf('String(x.id)===String(id)')>=0&&
   promote.toString().indexOf('S.crew[parseInt(idx,10)]')>=0&&
   promote.toString().indexOf('找不到该船员')>=0&&promote.toString().indexOf('阵亡水手不能晋升')>=0&&
   promote.toString().indexOf('已是满阶')>=0&&promote.toString().indexOf('经验不足：')>=0,
   '不再一律弹「该船员尚不可晋升」');
 add('AE3 · 晋升后重绘名册并保留滚动位置，toast 写明新阶',
   promote.toString().indexOf('showRoster()')>=0&&promote.toString().indexOf('TIER_NAME[u.tier]')>=0&&
   showRoster.toString().indexOf("$('modalBox').scrollTop=sc")>=0&&
   showRoster.toString().indexOf("$('modalBox').scrollTop")>=0,'名册不跳回顶部');
 add('AE4 · 晋升扣经验升阶且仍受 promotable 门控',(()=>{
   const bak=makeDefaultState(),u=makeCrew(1,'ae4')[0];bak.crew.push(u);bak.gold=200;
   const saveS=S;S=bak;u.tier=1;u.xp=xpNeed(1)+7;const ok=promotable(u);
   promote(u.id);const r=ok&&u.tier===2&&u.xp===7;S=saveS;return r;})(),
   '经验满 → 名册里点晋升');
 /* v25 巡检：战力同源 / 阶位压制 / 放慢进阶 / 改名 / 修船 / 黑吃黑 */
 add('AF1 · 单兵战力唯一入口，综合战力与逐 tick 同源',typeof tierPower==='function'&&
   unitPower.toString().indexOf('CFG.UNIT_BASE')>=0&&
   combatPower.toString().indexOf('unitPower(u,sea,tag)')>=0&&
   resolveBattle.toString().indexOf('unitPower(u,sea,k)')>=0&&
   resolveBattle.toString().indexOf('CFG.POWER_EDGE')>=0,'不再两处硬编码阶位公式');
 add('AF2 · 六阶系数递增，传奇 ≈ 王牌 1.15 倍（骑砍式），等级差进伤害',CFG.TIER_POWER.length===HERO_TIER&&
   CFG.TIER_POWER.every((x,i,a)=>i===0||x>a[i-1])&&CFG.TIER_POWER[NORM_MAX-1]/CFG.TIER_POWER[0]>=3&&
   CFG.POWER_EDGE>.7&&unitPower({tier:NORM_MAX,branch:'炮击',alive:true},0,'A')>
     3*unitPower({tier:1,branch:'炮击',alive:true},0,'A'),
   '见习 → 王牌 '+(CFG.TIER_POWER[NORM_MAX-1]/CFG.TIER_POWER[0]).toFixed(1)+'× / 传奇 '+(CFG.TIER_POWER[HERO_TIER-1]/CFG.TIER_POWER[0]).toFixed(1)+'×（英雄强在带兵加成）');
 add('AF3 · 2 级打 1 级伤亡显著更小，同阶死亡率对称',(()=>{
   const mk=(n,t)=>Array.from({length:n},(_,i)=>({id:'af'+i,branch:BRANCH[i%4],tier:t,alive:true,hurt:false,xp:0,buff:0}));
   const sd=(n,t)=>buildSide(mk(n,t),n,1,60,4);
   let win=0,diff=0,my=0,foe=0;
   for(let q=1;q<=12;q++){
    const a=resolveBattle(sd(12,2),sd(12,1),0,seedFor('af3a|'+q));
    if((1-a.ra)<(1-a.rb))win++;my+=(1-a.ra);foe+=(1-a.rb);
    const b=resolveBattle(sd(12,2),sd(12,2),0,seedFor('af3b|'+q));
    diff+=Math.abs((1-b.ra)-(1-b.rb));
   }
   return win>=10&&foe-my>1.2&&diff/12<.55;})(),'12 局等级压制实证 / 同阶随机伤亡对称');
 add('AF4 · 经验阶梯 V80 再加快 25%（配合重练），仍递增',CFG.XP_ARRIVE<=5&&CFG.XP_WIN<=10&&
   CFG.XP_SKIRMISH<=3&&CFG.XP_STEP[0]===48&&CFG.XP_STEP[2]===128&&CFG.XP_STEP[4]===280,
   '跑商 +'+CFG.XP_ARRIVE+' / 首阶 '+CFG.XP_STEP[0]+' 经验');
 add('AF5 · 名册可改名，名字进 unitTitle 与存档',typeof showRename==='function'&&
   typeof renameOk==='function'&&unitTitle.toString().indexOf('u.name')>=0&&
   showRoster.toString().indexOf("'rename'")>=0&&renameOk.toString().indexOf('u.name=n')>=0,
   '弹层内嵌输入，不用 prompt');
 add('AF6 · 修船纯金币，木材按本港买价折现',CFG.REPAIR_GOLD===80&&typeof repairCost==='function'&&
   repair.toString().indexOf("S.cargo['木材']")<0&&repairCost('东方商港')>repairCost('渔村港')&&
   renderDock.toString().indexOf('repairCost()')>=0,'工价 '+repairCost(S.port)+' 金 @'+S.port);
 add('AF7 · 相遇可选打劫，打赢抢货；对方分商船/劫掠队',typeof raidBattle==='function'&&
   eventCard.toString().indexOf('打劫这艘船')>=0&&vevent.toString().indexOf('raidBattle(ev)')>=0&&
   routeMates.toString().indexOf("'raider'")>=0&&raidBattle.toString().indexOf('addCargo')>=0&&
   raidBattle.toString().indexOf('CFG.RAID_BOUNTY')>=0,'黑吃黑 + 结伴对手');
 add('AF8 · 打劫复用 selfSide()：组队合并舰队兵力',raidBattle.toString().indexOf('selfSide()')>=0&&
   selfSide.toString().indexOf('CFG.DECAY')>=0&&raidBattle.toString().indexOf('fleetSize(S.lobby)')>=0&&
   raidBattle.toString().indexOf('按战力分账')>=0,'结伴出航不怕被劫');
 /* v26 巡检：动态供求、硬边界、利润压缩、同源入口 */
 add('AG1 · 行情参数有保底与上限，凸性递增',CFG.MKT_FLOOR>0&&CFG.MKT_FLOOR<1&&CFG.MKT_CAP>0&&
   CFG.MKT_CONVEX>0&&CFG.MKT_Q_MAX>0&&CFG.MKT_DECAY>0&&CFG.MKT_DECAY<=1&&
   mktMult('黑帆港','木材')===1,'保底 '+(1-CFG.MKT_FLOOR)+'× / 上限 '+(1+CFG.MKT_CAP)+'×');
 add('AG2 · 买多涨价、卖多跌价（逐份实证）',(()=>{
   const bak=S;S=makeDefaultState();S.gold=100000;
   const p='东方商港',g='珠宝',buy=[],sell=[];
   for(let i=0;i<6;i++){buy.push(marketPrice(p,g,S.day,'buy'));mktShift(p,g,1);}
   for(let i=0;i<6;i++){sell.push(marketPrice(p,g,S.day,'sell'));mktShift(p,g,-1);}
   const up=buy.every((x,i)=>i===0||x>=buy[i-1])&&buy[5]>buy[0];
   const dn=sell.every((x,i)=>i===0||x<=sell[i-1])&&sell[5]<sell[0];
   const r=up&&dn;S=bak;return r;})(),'6 份连续成交，价格单调变化');
 add('AG3 · 涨到顶 / 跌到底都停在硬边界，价格恒为正',(()=>{
   const bak=S;S=makeDefaultState();
   const p='渔村港',g='珠宝';
   for(let i=0;i<CFG.MKT_Q_MAX;i++)mktShift(p,g,1);
   const hi=mktMult(p,g),hb=marketPrice(p,g,S.day,'buy');
   for(let i=0;i<CFG.MKT_Q_MAX*2;i++)mktShift(p,g,-1);
   const lo=mktMult(p,g),lb=marketPrice(p,g,S.day,'sell');
   const r=Math.abs(hi-(1+CFG.MKT_CAP))<1e-9&&Math.abs(lo-(1-CFG.MKT_FLOOR))<1e-9&&
     hb>0&&lb>0&&Math.abs(mktLevel(p,g))<=CFG.MKT_Q_MAX;
   S=bak;return r;})(),'clamp 生效，水位不越界');
 add('AG4 · 贵货市场更薄，冲击随深度递增',(()=>{
   const a=mktImpact('渔村港','珠宝'),b=mktImpact('渔村港','木材');
   const bak=S;S=makeDefaultState();const p='东方商港',g='丝绸';
   const m0=mktMult(p,g);mktShift(p,g,1);const d1=mktMult(p,g)-m0;
   mktShift(p,g,1);const d2=mktMult(p,g)-m0-d1;S=bak;
   return a>b&&a<=CFG.MKT_IMPACT_MAX&&b>=CFG.MKT_IMPACT_MIN&&d2>d1;})(),
   '珠宝 '+ (CFG.MKT_STEP*(1+300*CFG.MKT_VALUE_K)).toFixed(3)+' vs 木材 '+(CFG.MKT_STEP*(1+12*CFG.MKT_VALUE_K)).toFixed(3));
 add('AG5 · 同城倒卖必亏（买 +10% / 卖 −10%）',(()=>{
   const bak=S;S=makeDefaultState();
   let bad=false;
   for(const p of PORTS)for(const g of GOODS)
    if(marketPrice(p,g,S.day,'sell')>=marketPrice(p,g,S.day,'buy'))bad=true;
   S=bak;return !bad;})(),'买 ×1.15 / 卖 ×0.85，且英雄加成不改变方向');
 add('AG6 · 同线连跑边际收益递减，跨现实日回归',(()=>{
   const bak=S;S=makeDefaultState();S.gold=1000000;
   const A='东方商港',B='渔村港',g='珠宝';
   const run=()=>{let cost=0,gain=0;
    for(let i=0;i<5;i++){cost+=marketPrice(A,g,S.day,'buy');mktShift(A,g,1);}
    for(let i=0;i<5;i++){gain+=marketPrice(B,g,S.day,'sell');mktShift(B,g,-1);}
    return gain-cost;};
   const first=run(),second=run();
   const qa=mktLevel(A,g),qb=mktLevel(B,g);decayMarket(1);
   const back=Math.abs(mktLevel(A,g))<Math.abs(qa)&&Math.abs(mktLevel(B,g))<Math.abs(qb);
   const r=first>0&&second<first*.5&&back&&tickRealDay.toString().indexOf('decayMarket(n)')>=0;
   S=bak;return r;})(),'第二趟净利腰斩 / 每日水位回落');
 add('AG7 · 买卖与市场/传闻共用唯一价格入口',buy.toString().indexOf("marketPrice(S.port,g,S.day,'buy')")>=0&&
   sell.toString().indexOf("marketPrice(S.port,g,S.day,'sell')")>=0&&
   buy.toString().indexOf('mktShift(S.port,g,1)')>=0&&sell.toString().indexOf('mktShift(S.port,g,-1)')>=0&&
   renderMarket.toString().indexOf('marketPrice(')>=0&&showIntel.toString().indexOf('marketQuote(')>=0&&
   buy.toString().indexOf('priceAt(S.port')<0&&sell.toString().indexOf('priceAt(S.port')<0,
   'marketQuote / marketPrice 单一来源');
 add('AG8 · 修船工价不随行情刷动，旧档补水位字段',
   repairCost.toString().indexOf("PRICE['木材'][p]")>=0&&repairCost.toString().indexOf('marketPrice(')<0&&
   migrate.toString().indexOf('st.market={}')>=0&&makeDefaultState.toString().indexOf('market:{}')>=0,
   '折现按固定基准价，存档可迁移');
 /* v27 巡检：舰队同源 / 按战力分账 / 结伴更稳 / 空舱打劫 */
 add('AH1 · fleetShips 唯一船表，selfSide/fight/打劫同源',typeof fleetShips==='function'&&
   typeof powerShares==='function'&&selfSide.toString().indexOf('fleetShips()')>=0&&
   fight.toString().indexOf('fleetShips()')>=0&&raidBattle.toString().indexOf('fleetShips()')>=0&&
   selfSide.toString().indexOf('CFG.DECAY')>=0,
   '好友的船并进同一支舰队，沿用指挥衰减');
 add('AH2 · 战力份额归一化，强船拿得多',(()=>{
   const bak=S;S=makeDefaultState();S.gold=600;S.crew=S.crew.concat(makeCrew(11,'ah2'));
   S.lobby={leader:'self',dest:'渔村港',members:[{id:'self',place:S.port,gold:600,cargo:{},ready:true}]
    .concat(makeLocals(S.port).map(m=>Object.assign({},m,{ready:true})))};
   const sh=powerShares(fleetShips(),0),sum=sh.reduce((a,x)=>a+x.share,0);
   const okk=Math.abs(sum-1)<1e-9&&sh.length===3&&sh.every(x=>x.power>0&&x.share>0)&&
    sh[0].share>sh[1].share&&sh[1].share>sh[2].share;
   S=bak;return okk;})(),'份额和 = 1，按各船独立战力');
 add('AH3 · 抢来的金币按战力分账且总额守恒',typeof splitGold==='function'&&
   raidBattle.toString().indexOf('splitGold(lootGold,shares)')>=0&&
   fight.toString().indexOf('splitGold(loot,powerShares(ships,0))')>=0&&
   aggregateFleet.toString().indexOf('cap*ps[i].share')>=0&&(()=>{
    const bak=S;S=makeDefaultState();S.gold=0;
    S.lobby={leader:'self',dest:'渔村港',members:[{id:'self',place:S.port,gold:0,cargo:{},ready:true}]
     .concat(makeLocals(S.port).map(m=>Object.assign({},m,{gold:0,ready:true})))};
    const sh=powerShares(fleetShips(),0),out=splitGold(301,sh),tot=out.self+out.ally1+out.ally2;
    const near=Math.abs(out.ally1-301*sh[1].share)<1.01&&Math.abs(out.ally2-301*sh[2].share)<1.01;
    S=bak;return tot===301&&near&&out.self>0;})(),
   'splitGold 余数归旗舰，好友按份额');
 add('AH4 · 结伴出海遇劫掠队明显更稳（实证）',(()=>{
   const bak=S;S=makeDefaultState();
   const r=PRNG(seedFor('ah4')),n=21,crew=mateCrew(n,'ah4',r,2,3);
   const B=buildSide(crew,n,1.1,68,5.2);
   const wins=A=>{let w=0;for(let q=1;q<=8;q++)if(resolveBattle(A,B,0,seedFor('ah4|'+q)).kind!=='战败')w++;return w;};
   const A1=selfSide(),w1=wins(A1);
   S.lobby={leader:'self',dest:'渔村港',members:[{id:'self',place:S.port,gold:600,cargo:{},ready:true}]
    .concat(makeLocals(S.port).map(m=>Object.assign({},m,{ready:true})))};
   const A2=selfSide(),w2=wins(A2),p1=combatPower(A1,0,'A'),p2=combatPower(A2,0,'A');
   const okk=p2>p1*1.3&&w2>=w1+4;
   S=bak;return okk;})(),'单船难赢，组队战力与胜场双升');
 /* v28 巡检：重伤状态、战力同源、两条恢复通道 */
 add('AI1 · 血尽分「重伤 / 阵亡」两支，重伤立刻退出战斗池',CFG.HURT_RATE>0&&CFG.HURT_RATE<1&&
   typeof isFit==='function'&&resolveBattle.toString().indexOf('pickFit(S[side].roster')>=0&&
   resolveBattle.toString().indexOf('dfd.hurt=true;dfd.hp=0')>=0&&
   resolveBattle.toString().indexOf('fitCount(S.A.roster)&&fitCount(S.B.roster)')>=0,
   '重伤率 '+Math.round(CFG.HURT_RATE*100)+'% / 可战人数不含伤员');
 add('AI2 · 重伤缩减综合战力、有效兵力与兵力表同源',(()=>{
   const bak=S;S=makeDefaultState();S.crew=S.crew.concat(makeCrew(11,'ai2'));
   const p0=combatPower(selfSide(),0,'A'),e0=fleetEff();
   const u=S.crew.find(x=>!x.captain&&!x.hero);markHurt(u,Date.now());
   const p1=combatPower(selfSide(),0,'A'),e1=fleetEff();
   const okk=p1<p0&&e1<e0&&fitCount(S.crew)===aliveCount(S.crew)-1&&
     combatPower.toString().indexOf('if(!isFit(u))continue')>=0&&
     crewTable.toString().indexOf('fitCount(S.crew)')>=0;
   S=bak;return okk;})(),'1 名重伤 → 战力与有效兵力同步下降，编制不变');
 add('AI3 · 重伤现实时间自然复役，歇脚一次全治不留名额上限',(()=>{
   const bak=S;S=makeDefaultState();S.crew=S.crew.concat(makeCrew(11,'ai3'));
   S.crew.slice(1,6).forEach((u,i)=>markHurt(u,Date.now()-CFG.HURT_HEAL_SEC*1000-1000));
   const a=healWounds(0,false),left=hurtList().length;
   S.crew.filter(u=>!u.hurt).slice(1,4).forEach(u=>markHurt(u,Date.now()));
   const b=healWounds(0,true);
   const okk=a.n===5&&left===0&&b.n===3&&hurtList().length===0&&
     rest.toString().indexOf('healWounds(0,true)')>=0&&CFG.REST_HEAL===undefined;
   S=bak;return okk;})(),'自然康复 5 名 / 歇脚把 3 名未到时间的一起治好');
 add('AI4 · 跨现实日全量康复，航行钟推进养伤计时',tickRealDay.toString().indexOf('healWounds(0,true)')>=0&&
   clockTick.toString().indexOf('healWounds(0,false)')>=0&&
   render.toString().indexOf('healWounds(0,false)')>=0,'不留跨日残废');
 add('AI5 · 英雄与船长只重伤不阵亡，且照样能复役',(()=>{
   const bak=S;S=makeDefaultState();
   const r=resolveBattle(buildSide(S.crew,fitCount(S.crew),1,50,4),
     buildSide(makeCrew(30,'ai5'),30,1.6,80,6),0,seedFor('ai5'));
   syncCrew(r);
   const cap=S.crew.find(u=>u.captain),okk=cap&&cap.alive&&(!cap.hurt||cap.hurtAt>0)&&
     healWounds(0,true).n>=0;
   S=bak;return okk;})(),'不会永久损失船长');
 add('AI6 · 旧档补养伤时间戳，休息文案写明治全部重伤',migrate.toString().indexOf('u.hurtAt=Date.now()')>=0&&
   drawerRest.toString().indexOf('重伤水手（无法战斗）')>=0&&
   renderTavern.toString().indexOf('治全部重伤')>=0&&
   rest.toString().indexOf('重伤 ')>=0,'虚弱 = 士兵重伤无法战斗');
 add('AI7 · 组队文案不替玩家定义空舱动机',
   renderLobby.toString().indexOf('找人会合')>=0&&
   renderLobby.toString().indexOf('劫掠队')<0&&
   eventCard.toString().indexOf('找猎物')<0&&
   eventCard.toString().indexOf('扛得住')<0&&
   eventCard.toString().indexOf('按各船战力分账')>=0,
   '空舱可会合/赶路，相遇卡只描述不改判');
 add('AH5 · 轻装结伴也能打劫，货物归旗舰',(()=>{
   const bak=S;S=makeDefaultState();
   for(const g of GOODS)S.cargo[g]=0;
   S.lobby={leader:'self',dest:'渔村港',members:[{id:'self',place:S.port,gold:600,cargo:{},ready:true}]
    .concat(makeLocals(S.port).map(m=>Object.assign({},m,{ready:true})))};
   const hold=Object.keys(S.cargo).reduce((a,g)=>a+S.cargo[g],0);
   const okk=hold===0&&fleetShips().length===3&&combatPower(selfSide(),0,'A')>0&&
     eventCard.toString().indexOf('按各船战力分账')>=0&&
     raidBattle.toString().indexOf('addCargo(g,m.cargo[g])')>=0;
   S=bak;return okk;})(),'空舱不绑定动机，抢货入旗舰货舱');
 add('AJ1 · 画框铺满屏幕且贴画 cover 等比不拉伸',(()=>{
   const w=$('wrap'),f=$('screenFrame');if(!w||!f)return false;
   const r=w.getBoundingClientRect(),fr=f.getBoundingClientRect();
   const vw=document.documentElement.clientWidth,vh=window.innerHeight;
   const bs=getComputedStyle($('page-port')).backgroundSize;
   return Math.abs(r.width-vw)<2&&Math.abs(r.height-vh)<2&&
     Math.abs(fr.width-vw)<2&&Math.abs(fr.height-vh)<2&&
     getComputedStyle(f).pointerEvents==='none'&&
     typeof fitWrap==='function'&&typeof stageBg==='function'&&!!$('bgfill')&&
     bs.indexOf('cover')>=0&&bs.indexOf('100% 100%')<0;
 })(),'金边贴屏幕四边 + cover 等比放大裁切 + 边角装饰不吞点击');
 add('AJ2 · 酒馆删明细按钮，4 张卡弹性等分免滑动',(()=>{
   const t=$('page-tavern');if(!t)return false;
   const big=t.querySelector('.f-big');
   const css=document.querySelector('head style').textContent;
   return renderTavern.toString().indexOf('⚓ 船长舱明细')<0&&
     renderTavern.toString().indexOf("setSlot('btn1','')")>=0&&
     !!$('backPort')&&
     renderTavern.toString().indexOf("'work','工'")>=0&&
     !t.querySelector('[data-act="hud"]')&&
     getComputedStyle(big).display==='flex'&&
     css.indexOf('.scene-tavern .fl{flex:1')>=0&&
     css.indexOf('.scene-tavern .mbtn{flex:1')>=0;
 })(),'按钮删掉 + 返回交给左上圆章 + 卡片随舞台等分');
 /* v38 巡检：六阶体系 / 普通兵封顶 / 英雄与船长同源 */
 add('AK1 · 六阶战力表，普通兵五阶封顶、英雄船长六阶封顶',CFG.TIER_POWER.length===6&&NORM_MAX===5&&HERO_TIER===6&&
   TIER_NAME[5]==='王牌'&&TIER_NAME[6]==='传奇'&&captainUnit().tier===1&&
   unitPower({tier:HERO_TIER,branch:'登船',alive:true},0,'A')>unitPower({tier:5,branch:'登船',alive:true},0,'A')&&
   unitPower({tier:5,branch:'登船',alive:true},0,'A')>3*unitPower({tier:1,branch:'登船',alive:true},0,'A'),
   CFG.TIER_POWER.map(x=>x.toFixed(1)+'×').join(' / '));
 add('AK2 · 英雄入队即见习，且与船长共用 tierPower 与阶位上限',(()=>{
   const hd=HEROES[0],hu={id:'hero-'+hd.id,branch:'登船',tier:1,alive:true,hurt:false,hero:true};
   return typeof recruitHero==='function'&&typeof tierMax==='function'&&
     recruitHero.toString().indexOf('tier:1,')>=0&&captainUnit().tier===1&&
     tierMax(hu)===HERO_TIER&&tierMax(captainUnit())===HERO_TIER&&tierMax({tier:1})===NORM_MAX&&
     Math.abs(unitPower(hu,0,'A')-unitPower(captainUnit(),0,'A'))<.001&&
     tierPower(6)===CFG.TIER_POWER[5]&&tierPower(99)===CFG.TIER_POWER[5];
 })(),'传奇单兵 = 见习 '+(CFG.TIER_POWER[HERO_TIER-1]/CFG.TIER_POWER[0]).toFixed(1)+' 倍，越界阶位自动钳到顶阶');
 add('AK3 · 普通兵五阶封顶，船长与英雄吃经验且能升到六阶',(()=>{
   const bak=S;S=makeDefaultState();S.gold=2000;S.crew=S.crew.concat(makeCrew(1,'ak3'));
   const u=S.crew.find(x=>!x.captain&&!x.hero);
   u.tier=4;u.xp=xpNeed(4)+3;promote(u.id);
   const five=u.tier===5&&u.xp===3&&!promotable(u);
   u.xp=xpNeed(5)+99;promote(u.id);
   const capped=u.tier===5&&!promotable(u);
   const cap=S.crew.find(x=>x.captain),cx=cap.xp;
   awardXp(50,'巡检');
   const eats=cap.xp===cx+50;
   cap.tier=NORM_MAX;cap.xp=xpNeed(NORM_MAX);promote(cap.id);
   const legend=cap.tier===HERO_TIER&&!promotable(cap)&&tierMax(cap)===HERO_TIER;
   const p5=unitPower(u,0,'A');
   const okk=five&&capped&&eats&&legend&&S.gold===1350&&p5>unitPower({tier:4,branch:u.branch,alive:true},0,'A')&&
     promote.toString().indexOf('u.tier>=tierMax(u)')>=0&&awardXp.toString().indexOf('tierMax(u)')>=0;
   S=bak;return okk;})(),'普通兵五阶王牌封顶；船长/英雄可升六阶传奇');
 add('AK4 · 旧档（无 xp 字段）船长/英雄回炉；正常存档保留船长/英雄阶位与经验',(()=>{
   const bak=S;
   /* 旧档：crew 没有 xp 字段 → 船长/英雄回 1 阶 0 经验，越界普通兵压回 5 阶 */
   S=makeDefaultState();S.crew=S.crew.concat(makeCrew(4,'ak4'));
   S.crew.forEach(u=>{delete u.xp;});
   S.crew.find(x=>x.captain).tier=HERO_TIER;
   S.crew.push({id:'hero-gunner',shipId:'self',branch:'炮击',tier:HERO_TIER,alive:true,hurt:false,hero:true,name:'炮术长·铁手'});
   const u0=S.crew.find(x=>!x.captain&&!x.hero);u0.tier=6;
   let m=migrate(S);
   const legacy=m.crew.find(x=>x.captain).tier===1&&m.crew.find(x=>x.captain).xp===0&&
     m.crew.find(x=>x.hero).tier===1&&m.crew.find(x=>x.hero).xp===0&&m.crew.find(x=>x.id===u0.id).tier===NORM_MAX;
   /* 正常档：已有 xp 字段 → 读档不再打回 1 阶（修 v42 起每次 load 重置的漏洞） */
   S=makeDefaultState();
   const cap=S.crew.find(x=>x.captain);cap.tier=3;cap.xp=77;
   S.heroes=['gunner'];
   S.crew.push({id:'hero-gunner',shipId:'self',branch:'炮击',tier:4,xp:33,alive:true,hurt:false,hero:true,name:'炮术长·铁手'});
   m=migrate(S);
   const keep=m.crew.find(x=>x.captain).tier===3&&m.crew.find(x=>x.captain).xp===77&&
     m.crew.find(x=>x.hero).tier===4&&m.crew.find(x=>x.hero).xp===33;
   /* 越界钳制 */
   S=makeDefaultState();S.crew.find(x=>x.captain).tier=9;S.crew.find(x=>x.captain).xp=-5;m=migrate(S);
   const clamp=m.crew.find(x=>x.captain).tier===HERO_TIER&&m.crew.find(x=>x.captain).xp===0;
   S=bak;return legacy&&keep&&clamp;})(),'无 xp 旧档回见习；有 xp 正常档保留 3 阶/77 经验与英雄 4 阶/33 经验；越界钳 1–6');
 /* v68 巡检：脏档容错 / 黑吃黑同源扣减 / 陈旧页归一 */
 add('AO1 · 存档脏值自检：非对象档回默认；金币负数/体力非数/统计 null/非法港口与残队全部归一',(()=>{
   const bak=S;
   const d0=migrate(null),d1=migrate('x'),d2=migrate([]);
   const okNull=!!d0&&d0.port===PORTS[0]&&typeof d0.gold==='number'&&!!d0.crew&&
     !!d1&&d1.port===PORTS[0]&&!!d2&&d2.port===PORTS[0];
   S=makeDefaultState();
   S.gold=-9;S.sta='x';S.morale='bad';S.port='火星港';S.stats.voyages=null;S.stats.fires='y';
   S.jail={sentence:-5};S.ship.dur='z';S.lobby={leader:'x',members:[]};
   const m=migrate(S);
   const okFix=m.gold>=0&&typeof m.sta==='number'&&isFinite(m.sta)&&m.sta>=0&&m.sta<=CFG.STA_MAX&&
     typeof m.morale==='number'&&m.morale>=1&&m.morale<=100&&PORTS.indexOf(m.port)>=0&&
     m.stats.voyages===0&&m.stats.fires===0&&!!m.jail&&m.jail.sentence>0&&m.jail.until>0&&
     typeof m.ship.dur==='number'&&m.ship.dur>=10&&m.lobby===null;
   S=bak;return okNull&&okFix;})(),'null/字符串/数组档 → 默认档；脏字段回落钳制，无 NaN 链');
 add('AO2 · 黑吃黑（v68）：未接战不发放战利品/处置；打劫真人同扣名册金币与各货物；捞出/刑满重置未准备',(()=>{
   const rt=raidBattle.toString(),bf=bailFriend.toString(),tf=tickFriends.toString();
   return rt.indexOf('if(noBattle(rep)){')>=0&&rt.indexOf('抢先脱离')>=0&&
     rt.indexOf('fr.gold=Math.max(0')>=0&&rt.indexOf('fr.cargo[g]=Math.max(0')>=0&&
     rt.indexOf('m.cargo[g]=Math.max(0')>=0&&rt.indexOf('lm.cargo[g]=Math.max(0')>=0&&
     bf.indexOf('m.ready=false')>=0&&bf.indexOf('f.ready=false')>=0&&tf.indexOf('m.ready=false')>=0;})(),
   'noBattle 提前返回不发钱货；fr.gold/fr.cargo/m.cargo/lm.cargo 同步递减；出狱 ready=false');
 add('AO3 · 上线兜底：陈旧页（战斗无遭遇 / 坐牢无刑期 / 航行无航次）登录自动回港',(()=>{
   const eg=enterGame.toString();
   return eg.indexOf("S.page==='battle'&&!S.encounter")>=0&&eg.indexOf("S.page==='jail'&&!S.jail")>=0&&
     eg.indexOf("S.page==='voyage'&&!S.voyage&&!S.gate")>=0&&eg.indexOf("go(S.page)")>=0;})(),
   'enterGame 读档后把不可能页面态归一到 port / jail / battle / voyage');
 /* v40 巡检：骑砍式阶位收敛 + 全窗口半透明 */
 add('AN1 · 传奇仅略强于王牌，不再一人顶六个兵',CFG.TIER_POWER.length===HERO_TIER&&
   CFG.TIER_POWER.every((x,i,a)=>i===0||x>a[i-1])&&
   CFG.TIER_POWER[HERO_TIER-1]/CFG.TIER_POWER[NORM_MAX-1]<=1.25&&
   CFG.TIER_POWER[HERO_TIER-1]/CFG.TIER_POWER[0]<=5,
   '传奇/王牌 '+(CFG.TIER_POWER[HERO_TIER-1]/CFG.TIER_POWER[NORM_MAX-1]).toFixed(2)+'× / 传奇/见习 '+(CFG.TIER_POWER[HERO_TIER-1]/CFG.TIER_POWER[0]).toFixed(1)+'×');
 add('AN2 · 船长与英雄单兵同源，练满传奇也不超过王牌 1.25 倍',(()=>{
   const cp6=unitPower({tier:HERO_TIER,branch:'登船',alive:true},0,'A'),
     ace=unitPower({tier:NORM_MAX,branch:'登船',alive:true},0,'A'),
     hu={id:'hero-gunner',branch:'登船',tier:HERO_TIER,alive:true,hurt:false,hero:true};
   return cp6>ace&&cp6/ace<=1.25&&Math.abs(unitPower(hu,0,'A')-cp6)<.001&&
     unitPower(captainUnit(),0,'A')<ace&&unitPower.toString().indexOf('tierPower(u.tier)')>=0;
 })(),'见习船长 '+unitPower(captainUnit(),0,'A').toFixed(2)+' / 传奇 '+unitPower({tier:HERO_TIER,branch:'登船',alive:true},0,'A').toFixed(2)+' / 王牌 '+unitPower({tier:NORM_MAX,branch:'登船',alive:true},0,'A').toFixed(2));
 add('AN3 · 英雄价值落在全队加成，buff 仍是唯一战力入口',(()=>{
   const b=heroBuffs(),p=b.power;
   return HEROES.some(h=>h.add==='power'&&h.val>0)&&
     buffedRoster([{tier:1,branch:'炮击',alive:true}]).every(u=>u.buff===p)&&
     unitPower.toString().indexOf('1+(u.buff||0)')>=0&&
     typeof buffSummary==='function';
 })(),'英雄位 '+SHIPS[0].heroes+'~'+SHIPS[3].heroes+' 位，覆盖 '+new Set(HEROES.map(h=>h.add)).size+' 类全队加成');
 add('AN4 · 坐镇指挥等级差仍按 POWER_EDGE 进逐 tick 伤害',CFG.POWER_EDGE>.7&&
   resolveBattle.toString().indexOf('CFG.POWER_EDGE')>=0&&
   unitPower.toString().indexOf('CFG.UNIT_BASE')>=0&&
   combatPower.toString().indexOf('unitPower(u,sea,tag)')>=0,
   'POWER_EDGE '+CFG.POWER_EDGE);
 add('AN5 · 窗口半透明与酒馆大卡同一套深青玻璃；底部船长舱条为读数清晰做成近不透明',(()=>{
   const A=el=>{const c=getComputedStyle(el),v=c.backgroundImage+'|'+c.backgroundColor;
     return [...v.matchAll(/rgba?\([^)]*\)/g)].map(m=>{
       const p=m[0].replace(/rgba?\(|\)/g,'').split(',');return p.length>3?+p[3]:1;});};
   const mx=a=>Math.max.apply(null,a.length?a:[1]);
   const box=A(document.getElementById('modalBox')),dr=A(document.getElementById('drawer')),
     hud=A(document.getElementById('hud')),big=A(document.querySelector('.frame.f-big')),
     mask=A(document.getElementById('modal')),toast=A(document.getElementById('toast'));
   return mx(box)<.88&&mx(box)>.5&&mx(dr)<.88&&mx(big)<.9&&
     mx(hud)>=.9&&mx(hud)<=1&&
     mx(mask)<.62&&mx(toast)<.9&&
     document.querySelector('style').textContent.indexOf('V40 · 窗口半透明')>=0;
 })(),'弹层 / 抽屉 / 贴画内框 / 遮罩 / toast 半透明（<0.9）；底条船长舱 rgba(.97–.98) 保证数值看得清');
 add('AN6 · 半透明后文字仍压暗底，保证贴图上看得清',(()=>{
   const css=document.querySelector('style').textContent;
   return css.indexOf('V40 · 窗口半透明')>=0&&
     css.indexOf('#modalBox .irow,#modalBox .fn,#drawer .irow')>=0&&
     css.indexOf('text-shadow:0 1px 2px rgba(0,0,0,.8)')>=0;
 })());
 add('AN7 · 半透明窗口打开时淡出底层文字，不叠字',(()=>{
   const css=document.querySelector('style').textContent;
   return css.indexOf('body.paneOpen .frame.f-big .fh')>=0&&
     openDrawer.toString().indexOf('paneOpen')>=0&&
     closeDrawer.toString().indexOf('paneOpen')>=0&&
     closeModal.toString().indexOf('paneOpen')>=0;
 })());
 /* v41 巡检：船无虚弱 / 歇脚全量治伤与浮动价 */
 add('AO1 · 船体没有虚弱状态，耐久才是船的唯一状态',CFG.REST_HEAL===undefined&&
   shipFactorOf.toString().indexOf('sh.weak')<0&&
   shipFactorOf.toString().indexOf('sh.dur/sh.maxdur')>=0&&
   repair.toString().indexOf('ship.weak')<0,
   '虚弱 = 士兵重伤，不再有船的 30% 战力惩罚');
 add('AO2 · 虚弱只来自重伤：30 人伤 10 人 → 可战 20 人、战力同比例下降',(()=>{
   const r=Array.from({length:30},(_,i)=>({id:'ao'+i,branch:BRANCH[i%4],tier:3,alive:true,hurt:false,buff:0}));
   const sd=x=>buildSide(x,30,1,60,4);
   const p0=combatPower(sd(r),0,'A');
   r.slice(0,10).forEach(u=>{u.hurt=true;u.hurtAt=Date.now();});
   const p1=combatPower(sd(r),0,'A');
   return fitCount(r)===20&&p1<p0&&Math.abs(p1/p0-20/30)<.01&&
     combatPower.toString().indexOf('if(!isFit(u))continue')>=0;
 })(),'可战 20/30 · 战力 ×0.67，遇到 25 人就不是满状态');
 add('AO3 · 歇脚一次治好全部重伤，名额不限',(()=>{
   const bak=S;S=makeDefaultState();S.crew=S.crew.concat(makeCrew(11,'ao3'));
   S.crew.slice(1,11).forEach((u,i)=>markHurt(u,Date.now()-1000*(i+1)));
   const n=hurtList().length,heal=healWounds(0,true);
   const okk=n===10&&heal.n===10&&hurtList().length===0&&
     rest.toString().indexOf('healWounds(0,true)')>=0&&
     rest.toString().indexOf('restCost()')>=0;
   S=bak;return okk;
 })(),'10 名重伤一次全好');
 add('AO4 · 歇脚价随伤员数浮动，无伤员只收体力钱',(()=>{
   const bak=S;S=makeDefaultState();S.crew=S.crew.concat(makeCrew(11,'ao4'));
   const c0=restCost();
   S.crew.slice(1,4).forEach(u=>markHurt(u,Date.now()));
   const c3=restCost();
   const okk=c0===CFG.REST_GOLD&&c3===CFG.REST_GOLD+3*CFG.REST_WOUND&&
     restCost.toString().indexOf('hurtList().length')>=0&&
     drawerRest.toString().indexOf('体力基础价')>=0&&
     drawerRest.toString().indexOf('治伤费')>=0;
   S=bak;return okk;
 })(),'基础 '+CFG.REST_GOLD+' 金 / 每名伤员 +'+CFG.REST_WOUND+' 金');
 add('AO5 · 战败不再写船体虚弱，只扣耐久并靠重伤降战力',(()=>{
   const f=fight.toString(),k=skirmish.toString(),r=raidBattle.toString();
   return f.indexOf('ship.weak')<0&&k.indexOf('ship.weak')<0&&r.indexOf('ship.weak')<0&&
     f.indexOf('S.ship.dur=Math.max(10,S.ship.dur-CFG.LOSE_DUR)')>=0&&CFG.LOSE_DUR===15&&
     syncCrew.toString().indexOf('markHurt')>=0&&
     renderBattle.toString().indexOf('船员重伤、可战人数下降')>=0;
 })());
 /* v42 巡检：船长/英雄养成 + 一样会重伤 */
 add('AP1 · 船长与英雄从见习起步，上限六阶，普通兵五阶',captainUnit().tier===1&&
   recruitHero.toString().indexOf('tier:1,')>=0&&tierMax(captainUnit())===HERO_TIER&&
   tierMax({hero:true})===HERO_TIER&&tierMax({tier:1})===NORM_MAX&&
   makeDefaultState().crew.filter(u=>u.captain||u.hero).every(u=>u.tier===1),
   '见习 → … → 王牌 → 传奇（第 5 个阈值 '+xpNeed(5)+' 经验）');
 add('AP2 · 同一套经验池：船长/英雄照样吃经验，满阶才停',(()=>{
   const bak=S;S=makeDefaultState();
   const cap=S.crew.find(x=>x.captain),cx=cap.xp;
   awardXp(30,'巡检');
   const eats=cap.xp===cx+30;
   cap.tier=HERO_TIER;const before=cap.xp;awardXp(30,'巡检');
   const full=cap.xp===before;
   S=bak;return eats&&full&&awardXp.toString().indexOf('u.captain||u.hero')<0;
 })(),'经验按 alive + tier<tierMax 发放，不再按身份豁免');
 add('AP3 · 船长/英雄可点晋升，普通兵六阶被钳回',(()=>{
   const bak=S;S=makeDefaultState();S.gold=2000;S.crew=S.crew.concat(makeCrew(1,'ap3'));
   const cap=S.crew.find(x=>x.captain);
   cap.tier=NORM_MAX;cap.xp=xpNeed(NORM_MAX);
   const okk=promotable(cap)&&tierMax(cap)===HERO_TIER;
   promote(cap.id);
   const six=cap.tier===HERO_TIER&&!promotable(cap);
   const u=S.crew.find(x=>!x.captain&&!x.hero);u.tier=HERO_TIER;S=migrate(S);
   const clamped=u.tier===NORM_MAX;
   S=bak;return okk&&six&&clamped&&promote.toString().indexOf('u.captain||u.hero')<0;
 })(),'晋升键对船长/英雄出现，第 6 阶是他们的专属终点');
 add('AP4 · 船长也会重伤：退出战斗池、战力下降',(()=>{
   const bak=S;S=makeDefaultState();S.crew=S.crew.concat(makeCrew(11,'ap4'));
   const p0=combatPower(selfSide(),0,'A'),n0=fitCount(S.crew);
   markHurt(S.crew.find(x=>x.captain),Date.now());
   const p1=combatPower(selfSide(),0,'A'),n1=fitCount(S.crew);
   const okk=n1===n0-1&&p1<p0&&!isFit(S.crew.find(x=>x.captain))&&hurtList().length===1;
   S=bak;return okk;
 })(),'船长重伤与 10 名水手重伤走同一个 isFit 入口');
 add('AP5 · 英雄与船长的伤员计入歇脚浮动价，歇脚一次全治好',(()=>{
   const bak=S;S=makeDefaultState();
   const cap=S.crew.find(x=>x.captain);
   const c0=restCost();markHurt(cap,Date.now());
   const c1=restCost(),r=healWounds(0,true);
   S=bak;return c0===CFG.REST_GOLD&&c1===CFG.REST_GOLD+CFG.REST_WOUND&&
     r.n===1&&r.names[0].indexOf('船长')>=0&&restCost.toString().indexOf('hurtList().length')>=0;
 })(),'船长养伤 +'+CFG.REST_WOUND+' 金，治好即复役');
 add('AP6 · 阵亡判定对船长/英雄一律转重伤，不会永久离队',(()=>{
   const bak=S;S=makeDefaultState();
   const cap=S.crew.find(x=>x.captain);
   const rep={kind:'战败',S:{A:{roster:S.crew.map(u=>({...u,alive:u.captain?false:u.alive}))}}};
   syncCrew(rep);
   const okk=cap.alive&&cap.hurt&&cap.hurtAt>0&&S.crew.indexOf(cap)>=0;
   S=bak;return okk&&syncCrew.toString().indexOf('u.hero||u.captain')>=0;
 })(),'战败软着陆仍保船长，但战力照扣');
 /* v43 巡检：导航作用域与状态互斥 */
 add('AQ1 · 在港判定唯一入口，离港态 go() 有页面白名单',typeof atPort==='function'&&
   atPort.toString().indexOf('!S.jail&&!S.voyage&&!S.encounter')>=0&&
   go.toString().indexOf('allow.indexOf(p)<0')>=0&&
   go.toString().indexOf("classList.toggle('inPort'")>=0,
   '在港 = 无入狱 / 无航次 / 无遭遇');
 add('AQ2 · 铜徽只在主页面显示，离港态整体隐藏',(()=>{
   const css=document.querySelector('head style').textContent;
   return css.indexOf('z-index:8;display:none}')>=0&&
     css.indexOf('body.inPort #copper{display:block')>=0&&
     go.toString().indexOf("atPort()&&p==='port'")>=0;
 })(),'主页面导航，不再是全局常驻按钮');
 add('AQ3 · 左上圆章只在港口内子页面出现',go.toString().indexOf('PORT_PAGES.indexOf(p)>=0')>=0&&
   PORT_PAGES.length===6&&PORT_PAGES.indexOf('port')<0&&PORT_PAGES.indexOf('battle')<0&&
   PORT_PAGES.indexOf('jail')<0&&PORT_PAGES.indexOf('street')>=0,'市 / 航 / 坞 / 酒 / 队 / 街 → 返回港口');
 add('AQ4 · 离港态名册只读，晋升与改名不渲染',(()=>{
   const src=showRoster.toString();
   return src.indexOf('const ro=!atPort()')>=0&&src.indexOf('!ro&&promotable(u)')>=0&&
     promote.toString().indexOf('portLocked()')>=0&&
     renameOk.toString().indexOf('portLocked()')>=0;
 })(),'船长舱 → 名册这条路径也封住');
 add('AQ5 · 港内操作统一走 portLocked() 兜底',(()=>{
   const fns=[buy,sell,repair,drink,rest,work,recruit,recruitHero,promote,renameOk,showRename,buyShip,switchShip,lobbyAct];
   return fns.length===fns_count()&&fns.every(f=>f.toString().indexOf('portLocked()')>=0)&&
     vevent.toString().indexOf('flowLocked()')>=0;
 })(),fns_count()+' 类港内动作 + 航程事件分流');
 add('AQ6 · 组队伤亡回写好友船，好友不再白嫖',(()=>{
   const bak=S;S=makeDefaultState();
   S.lobby={leader:'self',view:'leader',dest:'渔村港',
     members:[{id:'self',place:S.port,ready:true}].concat(makeLocals(S.port))};
   const A=selfSide(),B=buildSide(makeCrew(20,'foe'),20,1,60,4);
   const rep=resolveBattle(A,B,0,seedFor('aq6'));
   const dead=rep.S.A.roster.filter(u=>u.id.indexOf('ally')===0&&!u.alive).length;
   const before=JSON.stringify(S.lobby.members[1].crew);
   syncCrew(rep);
   const after=JSON.stringify(S.lobby.members[1].crew);
   S=bak;
   return dead>0&&before!==after&&syncCrew.toString().indexOf('S.lobby.members')>=0;
 })(),'好友船照常阵亡 / 重伤 / 出册');
 add('AQ7 · 遭遇战期间航行定时器全部停掉',armVoyage.toString().indexOf('if(S.encounter){stopClock();return;}')>=0&&
   armClock.toString().indexOf('S.encounter')>=0&&
   document.documentElement.innerHTML.indexOf('if(!atPort())S.page=')>=0,
   '航程暂停 + 旧档恢复归一到流程页');
 add('AP7 · 名册对船长/英雄显示阶位、经验条与晋升键',(()=>{
   const bak=S;S=makeDefaultState();save();go('port');showRoster();
   const t=document.getElementById('modalBody').textContent,
     rows=document.querySelectorAll('#modalBody .urow');
   let heroRow=null;for(const r of rows)if(r.textContent.indexOf('★ 船长·你')>=0)heroRow=r;
   const okk=!!heroRow&&heroRow.textContent.indexOf('1 阶 · 船长')>=0&&
     !!heroRow.querySelector('.xp')&&t.indexOf('都从见习起步')>=0&&
     t.indexOf('一样会重伤')>=0;
   closeModal();S=bak;return okk;
 })(),'文案与 DOM 同步到养成/重伤语义');
 add('AO6 · 旧存档自动清掉船体虚弱字段',migrate.toString().indexOf('delete st.ship.weak')>=0&&
   shipData.toString().indexOf('weak')<0&&equipShip.toString().indexOf('weak')<0&&
   renderDock.toString().indexOf('可战兵力')>=0);
 /* v39 巡检：动态难度与脱身阶梯 */
 add('AM1 · 威胁档随声望 / 悬赏单调不减，名望档封顶 '+CFG.FAME_TIER_MAX,(()=>{
   let last=-1,ok=true;
   for(let i=0;i<=2400;i+=60){const t=threatOf('敌船',{rep:i,bounty:0,lossStreak:0});if(t<last)ok=false;last=t;}
   last=-1;for(let j=0;j<=4000;j+=100){const t=threatOf('海军巡逻',{rep:0,bounty:j,lossStreak:0});if(t<last)ok=false;last=t;}
   return ok&&CFG.FAME_TIER_MAX===36&&CFG.FAME_TIER_REP===40&&
     threatOf('敌船',{rep:99999,bounty:99999,lossStreak:0})===CFG.FAME_TIER_MAX&&
     threatOf('海军巡逻',{rep:99999,bounty:99999,lossStreak:0})===CFG.FAME_TIER_MAX&&
     threatOf('敌船',{rep:120,bounty:0,lossStreak:0})===3;
 })(),'声望（每 40 名望 1 档）/ 悬赏（6×1.3^(悬赏/25−1) 反查档位）各自单调，名望档 0–'+CFG.FAME_TIER_MAX+'，120 名望 = T3');
 add('AM2 · 双旋钮分工：声望驱动江湖对手，通缉驱动海军',(()=>{
   const hi={rep:240,bounty:0,lossStreak:0},hb={rep:0,bounty:240,lossStreak:0};
   return threatOf('敌船',hi)>threatOf('敌船',hb)&&threatOf('海军巡逻',hb)>threatOf('海军巡逻',hi)&&
     threatOf('海军巡逻',{rep:0,bounty:45,lossStreak:0})>threatOf('敌船',{rep:0,bounty:45,lossStreak:0});
 })(),'两个旋钮交叉弱影响，主次分明');
 add('AM3 · V98 绝对档：敌方总战力 = 同档混编参考队 E(T) × 档系数（弱 0.935 / 平 1.00 / 强 1.05），与玩家战力脱钩',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.demoMode=false;S.friends=[];S.salt=21;S.ship=shipData('frigate');S.morale=70;
    S.crew=[captainUnit()].concat(makeCrew(23,'aj3'));
    const P=combatPower(selfSide(),0,'A'),T=3,E=v98E(T),ms=[CFG.TIER_WEAK,CFG.TIER_EVEN,CFG.TIER_STRONG];
    const r=ms.map((m,i)=>{const sd=seedFor('aj3|'+i),e=makeEnemy(sd,PRNG(sd),false,T,P,m);return combatPower(e,0,'A')/E;});
    ok=r.every((x,i)=>Math.abs(x-ms[i])<0.01)&&makeEnemy.toString().indexOf('v98Foe(v98E(')>=0&&
      makeEnemy.toString().indexOf('opt.legacy')>=0&&
      CFG.TIER_WEAK===.935&&CFG.TIER_EVEN===1&&CFG.TIER_STRONG===1.05&&CFG.TIER_STRONG_CAP===1.45;
   }catch(e){ok=false;}
   S=bak;return ok;})(),
   '弱 0.935× / 平 1.00× / 强 1.05× E(T)，实测贴合 ±1%；非 legacy 不再用玩家战力 P 锚定');
 add('AM4 · 战力上限保证撤离率恒 > 0，不会死锁',(()=>{
   const pa=100;
   return retreatChance(pa,pa*CFG.THREAT_CAP,0)>0&&retreatChance(pa,pa*CFG.THREAT_EXTREME,0)>0&&
     CFG.THREAT_EXTREME<1/CFG.RETREAT_FLOOR&&CFG.THREAT_CAP<1/CFG.RETREAT_FLOOR;
 })(),'1/1.9 = 0.53 > 撤离死线 '+CFG.RETREAT_FLOOR);
 add('AM5 · 敌方阶位随威胁上升：参考队头目阶 1→6（仅高档海军 6 阶），普通队 ≤5 阶',(()=>{
   const rng=PRNG(seedFor('aj5')),mx=e=>Math.max.apply(null,e.roster.map(u=>u.tier));
   const lo=makeEnemy(1,rng,false,0,0,1,{legacy:true}),hi=makeEnemy(2,rng,false,6,0,1,{legacy:true}),nav=makeEnemy(3,rng,true,6,0,1,{legacy:true});
   return mx(hi)>mx(lo)&&mx(hi)<=NORM_MAX&&mx(nav)===HERO_TIER&&
     makeEnemy(4,rng,true,3,0,1,{legacy:true}).roster.every(u=>u.tier<HERO_TIER)&&
     v98Recipe(0).hT===1&&v98Recipe(10).hT===3&&v98Recipe(27).hT===HERO_TIER&&
     v98Recipe(10).dist[1]>0&&v98Recipe(10).dist[3]>0&&HERO_TIER===6&&NORM_MAX===5;
 })(),'V98 混编参考队：兵阶分布随档上移，10 档有 3 阶、26 档起 6 阶头目（传奇对位）；旧锚定 / 驻守清剿走 legacy 仍随档上升');
 add('AM6 · 交涉价随威胁与货值上升，海军 ×1.5，被咬住禁用',(()=>{
   const bak=S;S=makeDefaultState();
   S.encounter={kind:'敌船',T:0,pinned:false};
   const a=parleyCost();S.encounter.T=4;const b=parleyCost();
   S.cargo['珠宝']=10;const c=parleyCost();
   S.encounter.kind='海军巡逻';const d=parleyCost();
   const okk=b>a&&c>b&&d>c&&parley.toString().indexOf('e.pinned')>=0&&
     renderBattle.toString().indexOf("btn('交涉 −'+parleyCost()")>=0;
   S=bak;return okk;
 })());
 add('AM7 · 弃货保船按比例丢货，不涨通缉、不扣耐久',(()=>{
   const f=abandonCargo.toString();
   return typeof abandonCargo==='function'&&f.indexOf('CFG.ABANDON_MIN')>=0&&
     f.indexOf('S.cargo[g]=n-d')>=0&&f.indexOf('S.bounty')<0&&f.indexOf('S.ship.dur')<0&&
     renderBattle.toString().indexOf("btn('弃货保船'")>=0;
 })(),'30%~50% 货物换脱离');
 add('AM8 · 投降仅海军可用，刑期打折且船员 / 船体不受损',(()=>{
   return typeof surrender==='function'&&surrender.toString().indexOf("e.kind!=='海军巡逻'")>=0&&
     surrender.toString().indexOf('CFG.SURRENDER_DISCOUNT')>=0&&
     imprison.toString().indexOf('discount||1')>=0&&
     Math.max(CFG.JAIL_FLOOR,Math.round(jailSentence(100)*CFG.SURRENDER_DISCOUNT))<jailSentence(100);
 })(),'刑期 ×'+CFG.SURRENDER_DISCOUNT);
 add('AM9 · 连败保底：连败 ≥2 或可战 ≤3 人不出强档，第 3 次必给绕开，胜仗清零',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.demoMode=false;S.friends=[];S.lossStreak=0;
    S.crew=[captainUnit()].concat(makeCrew(11,'am9'));
    const cnt=()=>{let n=0;for(let i=0;i<400;i++)if(foeTier('敌船',12,PRNG(seedFor('am9|'+i))).key==='strong')n++;return n;};
    const s0=cnt();
    S.lossStreak=2;const s2=cnt();
    S.lossStreak=0;S.crew=[captainUnit()].concat(makeCrew(2,'am9b'));const s3=cnt();
    ok=s0>0&&s2===0&&s3===0&&
      foeTier.toString().indexOf('CFG.MERCY_LOSSES')>=0&&foeTier.toString().indexOf('CFG.TIER_MERCY_CREW')>=0&&
      encounter.toString().indexOf('easyOut:(S.lossStreak||0)>=3')>=0&&
      sailAway.toString().indexOf('e.easyOut')>=0&&sailAway.toString().indexOf('endEncounter')>=0&&
      renderBattle.toString().indexOf('绕开（保底）')>=0&&fight.toString().indexOf('S.lossStreak=0')>=0;
   }catch(e){ok=false;}
   S=bak;return ok;})(),
   '正常 400 抽有强档 / 连败 2、可战 2 人强档 0；连败 ≥3 时 encounter 标 easyOut 给「绕开（保底）」；胜仗清零');
 add('AM10 · 战败漂流回出发港，不动英雄 / 船型 / 阶位',(()=>{
   return finishArrival.toString().indexOf('back?v.from:v.to')>=0&&
     fight.toString().indexOf('S.sailBack=true')>=0&&
     fight.toString().indexOf('S.ship.dur=Math.max(10,S.ship.dur-CFG.LOSE_DUR)')>=0&&CFG.LOSE_DUR===15&&
     fight.toString().indexOf('ship.weak')<0&&
     syncCrew.toString().indexOf('(u.hero||u.captain)&&!r.alive')>=0;
 })(),'代价只落在可再生资源');
 add('AM11 · 打赢强敌的战利品 / 声望 / 经验同步放大',(()=>{
   return CFG.THREAT_LOOT>0&&CFG.THREAT_REP_GAIN>0&&CFG.THREAT_XP>0&&
     fight.toString().indexOf('CFG.THREAT_LOOT*T')>=0&&
     fight.toString().indexOf('winRep(rep,T,rg)')>=0&&
     winRep.toString().indexOf('CFG.THREAT_REP_GAIN')>=0&&
     fight.toString().indexOf('CFG.THREAT_XP*T')>=0;
 })(),'难度上升不是纯负反馈');
 add('AM12 · 回落阀：入狱洗白通缉后海军威胁档下降',(()=>{
   const hi={rep:120,bounty:350,lossStreak:0},cl=wantedClear(350),lo={rep:120,bounty:350-cl,lossStreak:0};
   return cl>0&&threatOf('海军巡逻',hi)>threatOf('海军巡逻',lo)&&
     imprison.toString().indexOf('wantedClear(')>=0&&wantedClearRate.toString().indexOf('CFG.WANTED_CLEAR_RATE')>=0&&
     CFG.WANTED_DECAY>0&&CFG.REP_DECAY>0;
 })(),'入狱洗白（悬赏 350 洗 '+wantedClear(350)+'）后悬赏线回落、海军档下降；每日衰减仍在');
 add('AV1 · 8 张场景贴图已切 WebP（V90，q80）',(()=>{
   const css=document.querySelector('style').textContent;
   return ['market_bg','voyage_bg','battle_bg','lobby_bg','dock_bg','tavern_bg','jail_bg','port_bg']
     .every(n=>css.indexOf('./'+n+'.webp?v=95')>=0)&&css.indexOf('_bg.jpg')<0&&css.indexOf('?v=46')<0;
 })(),'919×1976 WebP q80：12 张 8.09MB → 2.70MB（省 67%）');
 add('AV2 · 舞台与港口背景同步走 WebP V90',(()=>{
   return fitWrap.toString().indexOf("stageBg(S.page)+'?v=95")>=0&&
     go.toString().indexOf("(PORT_BG[S.port]||'port_bg.webp')+'?v=95")>=0;
 })(),'避免浏览器 / CDN 继续读旧图');
 add('AV3 · 名册甲板贴图同走 WebP V90',(()=>{
   return document.querySelector('style').textContent.indexOf('roster_bg.webp?v=95')>=0;
 })(),'12 张场景/名册图统一 WebP + v=95');
 add('AW1 · 补给与粮食合一，点数/补给包字段彻底清除',(()=>{
   const st=makeDefaultState();
   return st.supply===undefined&&PRICE['补给包']===undefined&&CFG.FOOD_PER_SUPPLY===undefined&&
     (st.cargo['粮食']||0)>0&&GOODS.indexOf('粮食')>=0;
 })(),'唯一真值 S.cargo["粮食"]，开局 24 份');
 add('AW2 · 旧存档补给点折成粮食并删掉旧字段',(()=>{
   const st=makeDefaultState();st.supply=90;const m=migrate(st);
   return m.supply===undefined&&m.cargo['粮食']===54&&migrate.toString().indexOf('delete st.supply')>=0;
 })(),'90 点 → 30 份粮 + 开局 24 份，不再有两套资源');
 add('AW3 · HUD / 船长舱 / 航行页都读同一份粮数',(()=>{
   return renderRes.toString().indexOf("S.cargo['粮食']")>=0&&
     showHud.toString().indexOf("S.cargo['粮食']")>=0&&
     renderSailing.toString().indexOf("S.cargo['粮食']")>=0&&
     document.querySelector('[data-r="food"]')!==null;
 })(),'顶部常驻「粮食」+ 船长舱明细 + 航行页');
 add('AW4 · 出航耗粮唯一入口，粮食买卖仍走货舱与点差',(()=>{
   return sailTo.toString().indexOf('voyageFood(rt)')>=0&&buy.toString().indexOf('marketPrice')>=0&&
     renderMarket.toString().indexOf('补给包')<0&&sell.toString().indexOf('补给包')<0;
 })(),'市场不再有 +10 点补给包这一独立商品');
 add('AW5 · 缺粮仍能出航，按缺口掉士气（空舱劫掠队不被锁死）',
   CFG.FOOD_SHORT_MORALE>0&&CFG.FOOD_SHORT_CAP>0&&
   sailTo.toString().indexOf('S.morale=Math.max(1,S.morale-hunger)')>=0&&
   sailTo.toString().indexOf('补给不足')<0,
   '每缺 1 份 −'+CFG.FOOD_SHORT_MORALE+' 士气，上限 −'+CFG.FOOD_SHORT_CAP);
 add('AW6 · 补粮事件也进货舱，不会凭空多出一套补给点',(()=>{
   const src=vevent.toString()+arrive.toString();
   return src.indexOf("addCargo('粮食'")>=0&&src.indexOf('S.supply')<0&&
     typeof cargoRoom==='function';
 })(),'打捞 / 漂流物 / 并肩航行 / 小艇战利品统一给粮，受货舱约束');
 add('AX1 · 铜徽只在主页面，其余场景窗口拉满到金边内侧',(()=>{
   const css=document.querySelector('style').textContent;
   return css.indexOf('.f-art,.f-big{left:2.176%;width:94.3%}')>=0&&
     css.indexOf('.f-btn{left:6%;width:86%}')>=0&&
     css.indexOf('.scene-port .f-art,.scene-port .f-big{width:80.6%}')>=0&&
     FRAMES.art[2]===94.3&&FRAMES.big[2]===94.3&&FRAMES.btns[0][2]===86;
 })(),'内容框 80.6% → 94.3% / 按钮框 63.656% → 86%，主页面保留铜徽栏');
 add('AX2 · 主页面仍为铜徽留位，不被拉满窗口压住',(()=>{
   const css=document.querySelector('style').textContent;
   return css.indexOf('.scene-port .f-btn{left:11.425%;width:63.656%}')>=0&&
     css.indexOf('body.inPort #copper{display:block}')>=0&&
     PORT_PAGES.indexOf('port')<0;
 })(),'7 枚铜徽圆心 90.04%，窄框右缘 82.8% 不越界');
 add('AX3 · 贴图版本统一抬到 90（WebP），旧版号全部清除',(()=>{
   const css=document.querySelector('style').textContent;
   return css.indexOf('?v=44')<0&&css.indexOf('roster_bg.webp?v=95')>=0&&
     (css.match(/\?v=95/g)||[]).length>=9&&css.indexOf('?v=46')<0;
 })(),'CDN / 手机不会继续读旧版糊图');
 add('AX4 · 拉满后的窗口右缘不超过金边内沿',(()=>{
   const sc=$('page-market'),pt=$('page-port'),bak=sc.className,bak2=pt.className;
   sc.className='scene scene-market active';pt.className='scene scene-port active';
   const w=$('wrap').getBoundingClientRect();
   const b=sc.querySelector('.f-big').getBoundingClientRect();
   const p=pt.querySelector('.f-big').getBoundingClientRect();
   sc.className=bak;pt.className=bak2;
   return (b.right-w.left)/w.width<=.9651&&(b.left-w.left)/w.width>=.02&&
     (p.right-w.left)/w.width<.84;
 })(),'子页 ≤96.5% / 主页面 <84%');
 add('AX5 · 底部船长舱条与上方内容框不重叠',(()=>{
   const sc=$('page-market'),bak=sc.className;sc.className='scene scene-market active';
   const h=$('hud').getBoundingClientRect(),b=sc.querySelector('.f-big').getBoundingClientRect();
   sc.className=bak;
   return h.top>=b.bottom-1&&h.bottom<=window.innerHeight+1&&document.querySelector('#hud [data-r="gold"]')!==null&&
     document.querySelector('#hud').className.indexOf('capbar')>=0;
 })(),'船长舱条钉在屏幕底部（90.6% 起），内容框在其上方结束；金币常驻底条第二行');
 add('AY1 · 入狱/出狱收净遭遇态，不再卡空白地牢',(()=>{
   return imprison.toString().indexOf('S.encounter=null')>=0&&
     release.toString().indexOf('S.encounter=null')>=0&&
     release.toString().indexOf("go('port')")>=0&&
     imprison.toString().indexOf('syncTeamPort(S.port,true)')>=0&&
     syncTeamPort.toString().indexOf("L.view='leader'")>=0;
 })(),'战败与投降两条路径共用同一份清理；押入狱时船队留在出发港并重置准备');
 add('AY2 · 投降要缴保船钱、被没收货、掉士气',(()=>{
   return typeof surrenderFine==='function'&&surrenderFine()>=CFG.SURRENDER_FINE_BASE&&
     surrender.toString().indexOf('CFG.SURRENDER_CARGO')>=0&&
     surrender.toString().indexOf('CFG.SURRENDER_MORALE')>=0&&
     CFG.SURRENDER_FINE_CARGO>0;
 })(),'按威胁档 + 货值计价，收走 '+Math.round(CFG.SURRENDER_CARGO*100)+'% 货');
 add('AY3 · 隧道不限次数但每次付体力/士气，保留刑期硬下限',(()=>{
   return CFG.TUNNEL_STA===2&&CFG.TUNNEL_MORALE===1&&
     CFG.TUNNEL_MAX===undefined&&CFG.JAIL_FLOOR===15&&
     tunnel.toString().indexOf('j.digs')>=0&&
     tunnel.toString().indexOf('CFG.TUNNEL_MAX')<0&&
     tunnel.toString().indexOf('CFG.JAIL_FLOOR')>=0;
 })(),'每次体力 −'+CFG.TUNNEL_STA+' / 士气 −'+CFG.TUNNEL_MORALE+'，'+CFG.JAIL_FLOOR+'s 下限');
 add('AY4 · 投降洗白 = min(当前悬赏, 悬赏 × 20%–25% 封 25–80)',(()=>{
   const bak=S;S=makeDefaultState();let ok=true;
   for(let b=0;b<=900;b+=60){S.bounty=b;const c=surrenderClear(),
     lo=Math.min(b,clampNum(Math.round(b*.20),CFG.WANTED_CLEAR_MIN,CFG.WANTED_CLEAR_MAX)),
     hi=Math.min(b,clampNum(Math.round(b*.25),CFG.WANTED_CLEAR_MIN,CFG.WANTED_CLEAR_MAX));
     if(c<lo||c>hi)ok=false;}
   S.bounty=300;const c1=surrenderClear(),c2=surrenderClear();
   S.bounty=0;const c0=surrenderClear();
   S=bak;
   return ok&&c0===0&&c1>=60&&c1<=75&&c2>=60&&c2<=75&&
     CFG.WANTED_CLEAR_RATE===.2&&CFG.WANTED_CLEAR_SPAN===.05&&CFG.WANTED_CLEAR_MIN===25&&CFG.WANTED_CLEAR_MAX===80;
 })(),'悬赏 300 → 60–75 点；悬赏 0 不洗白（洗白不超过当前悬赏）；高悬赏封顶 80（旧固定 10% 口径作废）');
 add('AY5 · 事件免费粮收敛，缺粮惩罚加重',(()=>{
   const src=vevent.toString()+arrive.toString();
   return CFG.FOOD_SHORT_MORALE===5&&CFG.FOOD_SHORT_CAP===30&&
     src.indexOf("addCargo('粮食',2)")<0&&src.indexOf("addCargo('粮食',1")>=0;
 })(),'每缺 1 份 −'+CFG.FOOD_SHORT_MORALE+' 士气，上限 −'+CFG.FOOD_SHORT_CAP);
 add('AY6 · 开战与脱身函数都有战报态幂等守卫',(()=>{
   const fns={fight:fight,parley:parley,abandonCargo:abandonCargo,
     sailAway:sailAway,surrender:surrender,retreat:retreat};
   return Object.keys(fns).every(n=>/if\([^)]*S\.lastReport[^)]*\)return;/.test(fns[n].toString()));
 })(),'同一遭遇不能二次结算');
 add('AZ1 · 地牢不再有好友代付，赎身只由本人付金币',(()=>{
   return ransom.toString().indexOf('f.gold-=R')<0&&
     ransom.toString().indexOf('friendRansomDay')<0&&
     makeDefaultState.toString().indexOf('friendRansomDay')<0&&
     renderJail.toString().indexOf('每人每日')<0&&
     renderJail.toString().indexOf("'friend'")<0&&
     CFG.FRIEND_DISCOUNT<1&&friendRansom(100)<ransomCost(100);
 })(),'自赎金币销毁；捞人改到好友列表');
 /* ===== V50 好友列表巡检 ===== */
 add('BA1 · 名册即在线所有人，覆盖多地点与在港/航行/坐牢',(()=>{
   const fs=makeFriends(),st=new Set(fs.map(f=>f.state)),pl=new Set(fs.filter(f=>f.place).map(f=>f.place));
   return fs.length>=6&&fs.every(f=>f.online===true)&&st.has('port')&&st.has('sail')&&st.has('jail')&&
     pl.size>=3&&fs.some(f=>f.jail&&f.jail.sentence>0);
 })(),'人人在线，位置与状态可读');
 add('BA2 · 好友列表显示位置/状态，坐牢者旁有可点 ⛓ 图标',(()=>{
   const src=renderLobby.toString();
   return src.indexOf('好友列表')>=0&&src.indexOf('friendHere')>=0&&
     src.indexOf("'bail|'+f.id")>=0&&src.indexOf('捞 ')>=0&&
     src.indexOf('找人会合')>=0&&src.indexOf('劫掠队')<0;
 })(),'⛓ 由玩家点，不是坐牢者点');
 add('BA3 · 捞人由玩家金币支付，好友回到入狱前港口',(()=>{
   const bak=S;S=makeDefaultState();S.gold=2000;
   const f=S.friends.find(x=>x.jail),id=f.id,R=bailCost(f),g=S.gold,n=S.stats.ransoms,home=f.jail.home;
   bailFriend(id);
   const okk=S.gold===g-R&&S.stats.ransoms===n+1&&!f.jail&&f.state==='port'&&f.place===home;
   S=bak;return okk&&bailCost.toString().indexOf('friendRansom')>=0&&
     bailFriend.toString().indexOf('S.gold-=R')>=0;
 })(),'金币销毁，好友回港');
 add('BA4 · 金币不足捞不动，坐牢者不会被白嫖',(()=>{
   const bak=S;S=makeDefaultState();S.gold=2000;
   const f=S.friends.find(x=>x.jail),g=S.gold,n=S.stats.ransoms;S.gold=1;
   bailFriend(f.id);const okk=!!f.jail&&S.gold===1&&S.stats.ransoms===n;
   S=bak;return okk&&g>0;
 })(),'硬约束是自己的金币');
 add('BA5 · 只有同地点在港能组队，异地/航行/坐牢都被拒',(()=>{
   const bak=S;S=makeDefaultState();const fs=S.friends;
   const here=fs.filter(f=>friendHere(f)).length;
   inviteFriend(fs.find(f=>f.state==='jail').id);
   const a=!S.lobby;
   inviteFriend(fs.find(f=>f.state==='sail').id);
   const b=!S.lobby;
   inviteFriend(fs.find(f=>f.place&&f.place!==S.port&&f.state==='port').id);
   const c=!S.lobby;
   inviteFriend(fs.find(f=>friendHere(f)).id);
   const d=!!S.lobby&&S.lobby.members.length===2;
   S=bak;return here===2&&a&&b&&c&&d&&inviteFriend.toString().indexOf('friendHere(f)')>=0;
 })(),'同地点才可组队');
 add('BA6 · 旧档补名册；到港后船队保留（v67 不散队）且名册与漂移仍在',(()=>{
   const st=makeDefaultState();delete st.friends;const m=migrate(st);
   return m.friends.length>=6&&m.friends.every(f=>f.online===true)&&
     migrate.toString().indexOf('makeFriends()')>=0&&
     finishArrival.toString().indexOf('driftFriends()')>=0&&
     finishArrival.toString().indexOf('syncTeamPort(S.port,true)')>=0&&
     finishArrival.toString().indexOf('S.lobby=null')<0&&
     typeof driftFriends==='function';
 })(),'名册常驻；到港保留船队并同步位置 / 重置准备');
 /* ===== V51 经济节奏 / 队伍管理 / 刑期巡检 ===== */
 add('BB1 · 歇脚 200 金直接回满体力，治伤费仍按伤员浮动',(()=>{
   return CFG.REST_GOLD===200&&CFG.STA_REST===CFG.STA_MAX&&
     rest.toString().indexOf('S.sta=CFG.STA_MAX')>=0&&
     rest.toString().indexOf('healWounds(0,true)')>=0&&
     restCost.toString().indexOf('hurtList().length')>=0;
 })(),'−'+CFG.REST_GOLD+' 金 → '+CFG.STA_MAX+' 体力；伤员每人 +'+CFG.REST_WOUND+' 金');
 add('BB2 · 体力自然回复 10 秒 +1，明细不再硬编码 5 秒',(()=>{
   return CFG.STA_REGEN_SEC===10&&touchSta.toString().indexOf('CFG.STA_REGEN_SEC*1000')>=0&&
     showHud.toString().indexOf("CFG.STA_REGEN_SEC+' 秒 +1")>=0&&
     drawerRest.toString().indexOf('CFG.STA_REGEN_SEC')>=0;
 })(),'每 '+CFG.STA_REGEN_SEC+' 秒 +1');
 add('BB3 · 打工 −25 体力且不限次数，歇脚反套利仍成立',(()=>{
   return CFG.WORK_STA===25&&CFG.WORK_DAILY===undefined&&
     work.toString().indexOf('WORK_DAILY')<0&&
     CFG.WORK_GOLD*Math.floor(CFG.STA_MAX/CFG.WORK_STA)<CFG.REST_GOLD;
 })(),'回满可打 '+Math.floor(CFG.STA_MAX/CFG.WORK_STA)+' 工 = '+
   (CFG.WORK_GOLD*Math.floor(CFG.STA_MAX/CFG.WORK_STA))+' 金 < 歇脚 '+CFG.REST_GOLD+' 金');
 add('BB4 · 队长可解散、队员可退出，权限互斥且名册不动',(()=>{
   const bak=S;S=makeDefaultState();
   S.lobby={leader:'self',view:'leader',members:[{id:'self'},{id:'ally1'}]};
   leaveTeam();const a=!!S.lobby;
   dissolveTeam();const b=!S.lobby;
   S.lobby={leader:'self',view:'mate',members:[{id:'self'},{id:'ally1'}]};
   dissolveTeam();const c=!!S.lobby;
   leaveTeam();const d=!S.lobby;
   const n=S.friends.length;S=bak;
   return a&&b&&c&&d&&n===7&&dissolveTeam.toString().indexOf('isFleetLeader()')>=0&&
     leaveTeam.toString().indexOf('isFleetLeader()')>=0;
 })(),'解散 / 退出都只清队伍快照');
 add('BB5 · 点申请只弹确认窗，不直接把人拉进队',(()=>{
   const bak=S;S=makeDefaultState();S.lobby=null;
   showInvite('ally1');
   const okk=$('modal').className.indexOf('on')>=0&&!S.lobby&&
     $('modalBody').textContent.indexOf('申请组队')>=0&&
     document.querySelector('[data-act="inviteOk"][data-v="ally1"]')!==null;
   closeModal();S=bak;
   return okk&&renderLobby.toString().indexOf("'apply|'+f.id")>=0&&
     lobbyAct.toString().indexOf("'apply|'")>=0&&
     lobbyAct.toString().indexOf("'invite|'")<0;
 })(),'同意按钮在弹窗里，列表无直连入口');
 add('BB6 · 弹窗同意后才真正入队，仍受同地点约束',(()=>{
   const bak=S;S=makeDefaultState();S.lobby=null;
   inviteOk('ally3');const a=!S.lobby;
   inviteOk('ally1');const b=!!S.lobby&&S.lobby.members.length===2;
   S=bak;return a&&b&&inviteOk.toString().indexOf('closeModal()')>=0&&
     inviteOk.toString().indexOf('inviteFriend(id)')>=0;
 })(),'同意 → inviteFriend → friendHere 校验');
 add('BB7 · 刑期整体 ×3，15 秒下限与挖隧道不变',(()=>{
   return CFG.JAIL_BASE===60&&CFG.JAIL_BOUNTY===4.2&&CFG.JAIL_CAP===720&&
     jailSentence(45)===3*(20+Math.round(1.4*45))&&
     jailSentence(9999)===720&&CFG.JAIL_FLOOR===15&&CFG.TUNNEL_SEC===5&&
     renderJail.toString().indexOf('CFG.JAIL_CAP')>=0;
 })(),'通缉 45：83 秒 → '+jailSentence(45)+' 秒；封顶 '+CFG.JAIL_CAP+' 秒');
 add('BB8 · 文案与旧档一致：无每日次数、公式随 CFG 显示',(()=>{
   const src=renderTavern.toString()+drawerWork.toString()+work.toString()+showHud.toString();
   return src.indexOf('WORK_DAILY')<0&&drawerWork.toString().indexOf('不限次数')>=0&&
     showHud.toString().indexOf('每 5 秒')<0&&
     renderJail.toString().indexOf('封顶 240')<0;
 })(),'打工不限次数 / '+CFG.STA_REGEN_SEC+' 秒回复 / 刑期公式动态');
 /* ===== V52 胜仗声望 / 赠送金币 / 名册同源 巡检 ===== */
 add('BC1 · 胜仗统一走 winRep，战败与未接战一律 0',(()=>{
   return typeof winRep==='function'&&CFG.REP_WIN_MIN>0&&
     winRep({kind:'大胜'},0,CFG.REP_WIN_BIG)>=CFG.REP_WIN_BIG&&
     winRep({kind:'战败'},6,CFG.REP_WIN_BIG)===0&&
     winRep({kind:'敌方撤离'},6,CFG.REP_WIN_BIG)===0&&
     winRep({kind:'险胜'},6,CFG.REP_WIN_SMALL)>CFG.REP_WIN_SMALL&&
     fight.toString().indexOf('winRep(rep,T,rg)')>=0&&
     skirmish.toString().indexOf('winRep(rep,0,CFG.REP_SKIRMISH)')>=0&&
     raidBattle.toString().indexOf('winRep(rep,0,CFG.RAID_REP)')>=0;
 })(),'主战斗 / 海上冲突 / 黑吃黑同入口，威胁档放大');
 add('BC2 · 黑吃黑与抢商队胜利不再倒扣声望',(()=>{
   return CFG.RAID_REP>0&&CFG.REP_MERCHANT_WIN>0&&
     raidBattle.toString().indexOf('S.rep=Math.max(0,S.rep+CFG.RAID_REP)')<0&&
     vevent.toString().indexOf('S.rep=Math.max(0,S.rep-3)')<0&&
     vevent.toString().indexOf('winRep(rep,0,CFG.REP_MERCHANT_WIN)')>=0;
 })(),'名声与通缉同时上涨，不再是净负链');
 add('BC3 · 三种战斗胜利声望都真的增加',(()=>{
   const bak=S;S=makeDefaultState();
   let r1,r2,r3;
   /* 主战斗：构造必胜遭遇 */
   S.salt=1;S.encounter={kind:'敌船',T:0,enemy:buildSide(makeCrew(3,'bc3'),3,.5,30,1)};
   const p0=S.rep;fight();r1=S.rep-p0;
   /* 海上冲突：skirmish 用弱敌 */
   S=makeDefaultState();const q0=S.rep;
   skirmish({i:99,seed:'bc3sim'},2,.4,buildSide(makeCrew(2,'bc3w'),2,.5,30,1));r2=S.rep-q0;
   /* 黑吃黑：相遇卡 + 弱敌 */
   S=makeDefaultState();const t0=S.rep;
   S.voyage={from:'黑帆港',to:'渔村港',sea:0,start:Date.now(),at:Date.now()+60000,
     mates:[{fid:'ally2',name:'独眼·玛拉',gold:100,cargo:{},crew:makeCrew(2,'bc3b'),
       shipF:.6,morale:30,maneuver:2}],events:[]};
   raidBattle({seed:'bc3raid',mate:0});r3=S.rep-t0;
   S=bak;return r1>0&&r2>0&&r3>0;
 })(),'端到端实测三条胜利路径的声望增量');
 add('BC4 · 赠送走确认弹窗，整数/上限/余额三道校验',(()=>{
   const bak=S;S=makeDefaultState();save();go('lobby');
   const e=document.querySelector('[data-act="lobby"][data-v="gift|ally1"]');
   clickA('lobby','gift|ally1');
   const ok1=!!e&&document.getElementById('modal').className.indexOf('on')>=0&&
     document.getElementById('modalBody').textContent.indexOf('赠金币')>=0&&
     document.getElementById('modalBody').textContent.indexOf('赠物品')>=0&&
     !!document.querySelector('[data-act="giftOk"][data-v="ally1"]')&&
     !!document.getElementById('giftInput');
   closeModal();S=bak;
   return ok1&&CFG.GIFT_CAP===500&&CFG.GIFT_MIN===1&&
     giftOk.toString().indexOf('CFG.GIFT_CAP')>=0&&
     giftOk.toString().indexOf('S.gold<n')>=0&&
     giftOk.toString().indexOf('Number.isInteger(n)')>=0&&
     renderLobby.toString().indexOf("'gift|'+f.id")>=0;
 })(),'弹窗 + 50/100/200 快捷档 + 硬校验');
 add('BC5 · 赠送是纯 sink：自己扣、好友加、无返利',(()=>{
   const bak=S;S=makeDefaultState();S.gold=600;save();go('lobby');
   const f=friendById('ally1'),g=S.gold,fg=f.gold,st=S.stats.gifts;
   showGift('ally1');document.getElementById('giftInput').value='120';
   const before=S.gold;giftOk('ally1');
   const ok1=S.gold===g-120&&f.gold===fg+120&&S.stats.gifts===st+1&&
     S.stats.giftGold===120&&before===g;
   /* 非法金额：0 / 小数 / 超上限 / 超余额 一律不扣钱 */
   const g2=S.gold;showGift('ally1');
   for(const v of ['0','12.5','501','abc','99999']){
     document.getElementById('giftInput').value=v;giftOk('ally1');}
   const ok2=S.gold===g2&&f.gold===fg+120&&S.stats.gifts===st+1;
   closeModal();S=bak;return ok1&&ok2;
 })(),'送 120 金成功；五种非法输入全部被拦');
 add('BC6 · 赠送后队伍快照同步，经济独立巡检不误报',(()=>{
   const bak=S;S=makeDefaultState();S.gold=600;inviteFriend('ally1');
   const m=S.lobby.members.find(x=>x.id==='ally1'),g0=m.gold;
   showGift('ally1');document.getElementById('giftInput').value='100';giftOk('ally1');
   const ok1=m.gold===g0+100;
   /* 刻意让两名成员金币与货舱内容相同，旧的值相等判定会误报 */
   S.lobby.members.forEach(x=>{x.gold=600;x.cargo={};});
   const ok2=economyIsolated(S.lobby)&&
     economyIsolated({members:[{id:'a',gold:1,cargo:{}},{id:'b',gold:1,cargo:{}}]});
   S=bak;return ok1&&ok2;
 })(),'快照同步 + 同额不再被判为经济合并');
 add('BC7 · 捞人开确认窗，确认前不扣钱',(()=>{
   const bak=S;S=makeDefaultState();S.gold=600;save();go('lobby');
   const f=friendById('ally7'),g=S.gold,n=S.stats.ransoms,R=bailCost(f);
   clickA('lobby','bail|ally7');
   const ok1=S.gold===g&&S.stats.ransoms===n&&!!f.jail&&
     document.getElementById('modal').className.indexOf('on')>=0&&
     !!document.querySelector('[data-act="bailOk"][data-v="ally7"]');
   bailOk('ally7');
   const ok2=S.gold===g-R&&S.stats.ransoms===n+1&&!f.jail;
   S=bak;return ok1&&ok2&&lobbyAct.toString().indexOf("'bail|'")>=0&&
     lobbyAct.toString().indexOf('showBail(')>=0;
 })(),'误触不再一次扣掉 531 金');
 add('BC8 · 好友刑期按时间戳届满，名册与海上相遇同源且打劫回写',(()=>{
   const bak=S;S=makeDefaultState();
   const f=friendById('ally7'),sen=f.jail.sentence,home=f.jail.home;
   f.jail.until=Date.now()-1000;tickFriends();
   const ok1=!f.jail&&f.state==='port'&&f.place===home&&sen===jailSentence(CFG.FRIEND_JAIL_WANTED);
   /* 名册船同源：相遇卡带 fid，且可被劫金币不超上限 */
   const v={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now(),at:Date.now()+60000};
   const mates=routeMates(v),named=mates.filter(m=>m.fid);
   const ok2=named.length>0&&named.every(m=>{
     const fr=friendById(m.fid);return fr&&m.name===fr.name&&m.gold<=CFG.RAID_GOLD_CAP;})&&
     routeMates.toString().indexOf('S.friends')>=0&&
     raidBattle.toString().indexOf('fr.gold=Math.max(0')>=0&&
     sailTo.toString().indexOf('f.state=\'sail\'')>=0;
   S=bak;return ok1&&ok2&&tickFriends.toString().indexOf('f.jail.until')>=0;
 })(),'刑满自动出狱 / 抢的是真人的钱，堵住赠送→打劫套利');
 add('BC9 · 晋升经验 ×0.8（V80 加快 25%），仍递增且手动晋升不变',(()=>{
   return CFG.XP_STEP.join('/')==='48/80/128/192/280'&&
     CFG.XP_STEP.every((x,i)=>x===Math.round([60,100,160,240,350][i]*0.8))&&
     xpNeed(1)===48&&xpNeed(5)===280&&xpNeed(1)<xpNeed(5)&&
     typeof promote==='function'&&promotable.toString().indexOf('xpNeed(u.tier)')>=0;
 })(),'首阶 48 经验 / 船长传奇 280 经验');
 add('BD1 · 航线常驻 NPC 有名字/身份/海段，出航按海段锁进快照',(()=>{
   return SEA_NPCS.length>=8&&new Set(SEA_NPCS.map(p=>p.seg)).size===4&&
    SEA_NPCS.every(p=>p.name&&p.tag&&p.crew>0&&p.shipF>0)&&
    npcsOnSegs([0]).every(p=>p.seg===0)&&typeof routeNpcs==='function'&&
    sailTo.toString().indexOf('v.npcs=routeNpcs(v)')>=0;
 })(),'9 位 NPC / 4 条海段 / 出航锁定');
 add('BD2 · 每位航线 NPC 一张保底卡，优先级低于真人相遇',(()=>{
   const ev=makeVoyageEvents('s53',2,10,[],[{at:Date.now()+1000,name:'x'}]);
   const np=ev.filter(e=>e.type==='npc');
   return np.length===1&&np[0].guaranteed===true&&np[0].priority===CFG.PRIO_NPC&&
    ev.filter(e=>e.type==='meet').length===0&&CFG.PRIO_REAL>CFG.PRIO_NPC&&
    ev.every((e,i)=>e.i===i);
 })(),'priority 真人 2 > NPC 1');
 add('BD3 · 两张真人相遇卡同时到期时排在 NPC 卡之前',(()=>{
   const t=Date.now()+60000;
   const ev=makeVoyageEvents('s53b',1,10,[{meetAt:t},{meetAt:t}],[{at:t,name:'n'}]);
   const same=ev.filter(e=>e.at===t);
   return ev.filter(e=>e.type==='meet').length===2&&
    ev.filter(e=>e.type==='meet').every(e=>e.priority===CFG.PRIO_REAL&&e.guaranteed===true)&&
    same.length===3&&same[0].type==='meet'&&same[1].type==='meet'&&same[2].type==='npc'&&
    ev.every((e,i)=>e.i===i);
 })(),'同时间真人先出');
 add('BD4 · currentEvent 只挑已到期里优先级最高的卡',(()=>{
   const bak=S;S=makeDefaultState();const t=Date.now()-1000;
   S.voyage={events:[{i:0,at:t,done:false,priority:1,type:'npc'},
                     {i:1,at:t,done:false,priority:2,type:'meet'}],at:Date.now()+60000,start:Date.now()};
   const e=currentEvent();S=bak;
   return !!e&&e.type==='meet'&&currentEvent.toString().indexOf('CFG.PRIO_NPC')>=0;
 })(),'真人卡先出，NPC 让位');
 add('BD5 · 真人模式不再把 MATE_NAMES 的 NPC 船当玩家',(()=>{
   const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
   const v={from:S.port,to:'渔村港',segs:[0],start:Date.now(),at:Date.now()+60000};
   const m=routeMates(v);S=bak;
   return m.length===0&&routeMates.toString().indexOf('S.demoMode!==false')>=0&&
    routeMates.toString().indexOf('S.demoMode===false')>=0;
 })(),'空名册 = 无玩家相遇，NPC 归航线');
 add('BD6 · 一键清演示名册，且旧档 load 不回填 NPC',(()=>{
   const bak=S;S=makeDefaultState();save();go('port');
   const n=S.friends.length;clearDemoRoster();
   const ok1=S.demoMode===false&&S.friends.length===0&&!S.lobby;
   const m=migrate({...S,friends:[]});S=bak;
   return ok1&&n===7&&m.friends.length===0&&m.demoMode===false&&
    migrate.toString().indexOf('Array.isArray(st.friends)')>=0;
 })(),'清完只剩真人，刷新也不会再冒出 NPC 群友');
 add('BD7 · 登记真实玩家字段完整，同地点可组队',(()=>{
   const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
   const f=registerRealPlayer('真人·甲',S.port);
   const ok1=f.demo===false&&f.real===true&&f.online===true&&f.crew.length>0&&
     f.state==='port'&&friendHere(f)&&S.friends.length===1;
   inviteFriend(f.id);const ok2=!!S.lobby&&S.lobby.members.length===2;
   S=bak;return ok1&&ok2&&typeof registerRealPlayer==='function';
 })(),'名册 / 捞人 / 赠送 / 组队共用一套字段');
 add('BD8 · 同海段的真人单人与组队出航都能碰上',(()=>{
   const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
   ['甲','乙','丙'].forEach(n=>{const f=registerRealPlayer(n,S.port);sendRealToSea(f,'黑帆港','渔村港');});
   const v={from:S.port,to:'渔村港',segs:[0],start:Date.now()-1000,at:Date.now()+60000};
   const alone=routeMates(v).filter(m=>m.real&&!m.demo).length;
   /* 队员用队伍快照表达，不破坏「同地点才可组队」的前置条件 */
   S.lobby={leader:'self',view:'leader',dest:'渔村港',members:[
     {id:'self',place:S.port,ready:true},{id:S.friends[0].id,place:null,ready:true}]};
   const team=routeMates(v).filter(m=>m.real&&!m.demo).length;
   S=bak;return alone===3&&team===2&&CFG.MAX_REAL_MEETS>=3;
 })(),'同段真人组队排除队员，剩余仍必遇');
 add('BD9 · 工具面板清名册入口与好友列表空态',(()=>{
   const bak=S;S=makeDefaultState();save();go('port');
   const src=showTools.toString();
   const has=src.indexOf("'clearDemo'")>=0&&src.indexOf("'addReal'")>=0&&
     src.indexOf('演示名册')>=0&&showHud.toString().indexOf("'tools'")>=0;
   clearDemoRoster();
   const ok1=S.demoMode===false&&S.friends.length===0;
   go('lobby');
   const empty=document.querySelector('#page-lobby [data-slot="big"]').textContent.indexOf('暂无真实玩家在线')>=0;
   S=bak;return has&&ok1&&empty;
 })(),'上线开关与空态文案');
 add('BE1 · 真人航线快照字段完整且可直接喂给 sameRoute',(()=>{
   const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
   const f=registerRealPlayer('航海·甲','黑帆港');
   const ok1=sendRealToSea(f,'黑帆港','渔村港')&&f.state==='sail'&&f.place===null&&
     f.from==='黑帆港'&&f.to==='渔村港'&&f.segs.join()==='0'&&f.start>0&&f.at>f.start;
   const v={from:'黑帆港',to:'渔村港',segs:[0],start:f.start,at:f.start+60000};
   S=bak;return ok1&&typeof sendRealToSea==='function'&&
     sendRealToSea.toString().indexOf('f.segs=segs')>=0;
 })(),'from/to/segs/start/at 与 v 同构');
 add('BE2 · 真人模式候选池只认在海上且同海段的真人',(()=>{
   const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
   const a=registerRealPlayer('在港甲','黑帆港'),b=registerRealPlayer('异段乙','皇家港'),
     c=registerRealPlayer('同段丙','黑帆港'),d=registerRealPlayer('坐牢丁','黑帆港');
   sendRealToSea(b,'皇家港','东方商港');   /* seg 2，不相交 */
   sendRealToSea(c,'黑帆港','渔村港');     /* seg 0，相交 */
   d.jail={sentence:60,wanted:60,home:'黑帆港',until:Date.now()+60000};d.state='jail';
   const v={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now()-1000,at:Date.now()+60000};
   const m=routeMates(v);const names=m.map(x=>x.name);
   S=bak;return m.length===1&&names.indexOf('同段丙')>=0&&
     names.indexOf('在港甲')<0&&names.indexOf('异段乙')<0&&names.indexOf('坐牢丁')<0;
 })(),'在港 / 异段 / 坐牢一律不相遇');
 add('BE3 · 不同海段真人不会相遇，部分交集仍算同段',(()=>{
   const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
   const a=registerRealPlayer('甲','皇家港'),b=registerRealPlayer('乙','渔村港');
   sendRealToSea(a,'皇家港','东方商港');   /* [2] */
   sendRealToSea(b,'渔村港','皇家港');     /* [1] */
   const v1={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now()-1000,at:Date.now()+60000};
   const v2={from:'黑帆港',to:'皇家港',segs:[0,1],start:Date.now()-1000,at:Date.now()+90000};
   const n1=routeMates(v1).length,n2=routeMates(v2).map(m=>m.name);
   S=bak;return n1===0&&n2.length===1&&n2[0]==='乙'&&
     sameRoute({segs:[0,1],start:0,at:60000},{segs:[1,2],start:10000,at:70000})===true;
 })(),'同海段即算，不要求完整航次一致');
 add('BE4 · 航程时间窗不重叠的真人也不会相遇',(()=>{
   const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
   const f=registerRealPlayer('过期甲','黑帆港');sendRealToSea(f,'黑帆港','渔村港');
   f.start=Date.now()-900000;f.at=Date.now()-600000;   /* 早已跑完 */
   const v={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now(),at:Date.now()+60000};
   const n=routeMates(v).length;
   S=bak;return n===0&&sameRoute(v,{segs:[0],start:Date.now()-900000,at:Date.now()-600000})===false;
 })(),'沿用 AA2 的时间窗语义');
 add('BE5 · 相遇快照取自真人自身航线，且不反向改写名册状态',(()=>{
   const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
   const f=registerRealPlayer('甲','黑帆港');sendRealToSea(f,'黑帆港','渔村港');
   const snap={state:f.state,place:f.place,segs:f.segs.join(),from:f.from,to:f.to};
   S.port='黑帆港';S.sta=CFG.STA_MAX;S.cargo['粮食']=40;save();go('port');
   sailTo('渔村港');
   const m=S.voyage.mates[0]||{},after={state:f.state,place:f.place,segs:f.segs.join(),from:f.from,to:f.to};
   const ok1=!!m.fid&&m.fid===f.id&&m.segs.join()===f.segs.join()&&m.from===f.from&&
     sameRoute(S.voyage,m)&&S.voyage.events.some(e=>e.type==='meet'&&e.priority===CFG.PRIO_REAL);
   stopClock();S.voyage=null;S.encounter=null;S.lobby=null;
   S=bak;return ok1&&JSON.stringify(snap)===JSON.stringify(after)&&
     sailTo.toString().indexOf('S.demoMode!==false')>=0;
 })(),'同段过滤是前置条件，不再事后硬塞');
 add('BE6 · 组队排除队员后，剩余同段真人仍必遇',(()=>{
   const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
   ['甲','乙','丙'].forEach(n=>{const f=registerRealPlayer(n,'黑帆港');sendRealToSea(f,'黑帆港','渔村港');});
   S.lobby={leader:'self',view:'leader',dest:'渔村港',members:[
     {id:'self',place:'黑帆港',ready:true},{id:'real1',place:null,ready:true}]};
   const v={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now()-1000,at:Date.now()+60000};
   const m=routeMates(v);
   S=bak;return m.length===2&&m.every(x=>x.fid!=='real1');
 })(),'队员不进相遇名单');
 add('BE7 · 好友列表显示真人具体航线，漂移会派船 / 过期靠港',(()=>{
   const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
   const f=registerRealPlayer('甲','黑帆港');
   go('lobby');
   const before=document.querySelector('#page-lobby [data-slot="big"]').textContent;
   sendRealToSea(f,'黑帆港','渔村港');go('lobby');
   const after=document.querySelector('#page-lobby [data-slot="big"]').textContent;
   const ok1=after.indexOf('黑帆港 → 渔村港')>=0&&after.indexOf('近海')>=0&&
     after.indexOf('只有和你在同一海段')>=0;
   f.at=Date.now()-1;driftFriends();const g=friendById('real1');
   S=bak;return ok1&&g.state==='port'&&g.place==='渔村港'&&
     driftFriends.toString().indexOf('sendRealToSea')>=0;
 })(),'位置信息可信 + 名册持续流动');
 add('BE8 · 演示名册保持原行为，工具面板有派船入口',(()=>{
   const bak=S;S=makeDefaultState();save();go('port');
   const v={from:S.port,to:'渔村港',segs:[0],start:Date.now(),at:Date.now()+60000};
   const n=routeMates(v).filter(m=>m.demo).length;
   clearDemoRoster();
   /* 不能真调 showTools()：它内部会调 runAudit()，巡检里会无限递归 */
   const has=showTools.toString().indexOf("'addSea'")>=0&&
     showTools.toString().indexOf('派一位真人出海')>=0;
   S=bak;return n>=1&&has&&CFG.REAL_ROUTE_SEC>=VOYAGE_SEC;
 })(),'只收紧真人模式，演示体验不变');
 function clickA(a,v){const e=document.querySelector('[data-act="'+a+'"]'+(v!==undefined?'[data-v="'+v+'"]':''));if(e)e.click();}
 /* ===== v55 BF1–BF10 ===== */
 add('BF1 · 商品扩到 13 种且四港有价',GOODS.length===13&&GOODS.every(g=>PRICE[g]&&PORTS.every(p=>PRICE[g][p]>0))&&
   ['咸鱼干','蔗糖','布匹','火枪','染料','瓷器'].every(g=>GOODS.indexOf(g)>=0),'13 种 · 渔村咸鱼干最贱 '+PRICE['咸鱼干']['渔村港']+' 金');
 add('BF2 · 行情冲击软化，满舱买价涨幅守住硬边界',CFG.MKT_CAP<=.25&&CFG.MKT_FLOOR>=.15&&CFG.MKT_CONVEX<.1&&
   CFG.MKT_IMPACT_MAX<=.08&&CFG.BUY_LIFT===.10&&CFG.SELL_DROP===.10,'涨幅 ≤'+Math.round(CFG.MKT_CAP*100)+'% / 跌幅保底 −'+Math.round(CFG.MKT_FLOOR*100)+'%');
 add('BF3 · 航次页按当前行情标适销货',typeof tradeHint==='function'&&portCards.toString().indexOf('tradeHint')>=0&&
   (function(){const bak=S;S=makeDefaultState();const t=tradeHint('渔村港');S=bak;return typeof t==='string';})(),'宜购提示来自市场真价');
 add('BF4 · 通缉 ≥150 出航必遇海军缉盗舰（中段保底卡）',CFG.WANTED_NAVY_GUILD===150&&
   sailTo.toString().indexOf('WANTED_NAVY_GUILD')>=0&&makeVoyageEvents.toString().indexOf("'navy'")>=0&&
   eventCard.toString().indexOf("'navy'")>=0&&vevent.toString().indexOf("'navy'")>=0,'priority 1.5 介于 NPC 与真人之间');
 add('BF5 · 通缉阶梯拦截 + 封顶后打劫减半',CFG.WANTED_RAID_DIM===157&&CFG.RAID_LOOT_DIM===.5&&
   typeof dimRaid==='function'&&arrive.toString().indexOf('navyBoost')>=0&&
   raidBattle.toString().indexOf('dimRaid')>=0,'≥80 ×2 / ≥120 ×3 / 封顶收益 ×0.5');
 add('BF6 · 解雇士兵：船长不可解雇，英雄双重确认，无补偿',typeof showFire==='function'&&typeof fireOk==='function'&&
   showRoster.toString().indexOf("'fire'")>=0&&showRoster.toString().indexOf('!u.captain')>=0&&
   fireOk.toString().indexOf('船长不能解雇')>=0&&fireOk.toString().indexOf('S.gold+=')<0&&
   fireOk.toString().indexOf('S.heroes.splice')>=0,'腾编制出口 · 英雄位可回收');
 add('BF7 · 撤离加船速差：绝境靠快船可搏，不传速度行为不变',CFG.RETREAT_SPD_K>0&&CFG.RETREAT_SPD_CAP<=.2&&
   retreatChance(100,200)===0&&retreatChance(100,200,.5)===0&&
   retreatChance(100,200,0,.9)>0&&retreatChance(100,200,0,.9)<=CFG.RETREAT_SPD_CAP&&
   retreatChance(100,100)===.5&&encounter.toString().indexOf('espeed')>=0&&
   teamSpeed.toString().indexOf('m.speed<sp')>=0&&teamSpeed()<=(S.ship.speed),
 '速度差 ×'+Math.round(CFG.RETREAT_SPD_K*100)+'% / 组队取最慢船（teamSpeed≠相遇均速 fleetSpeed）');
 add('BF8 · 组队上限 5 人 +「船员编制」消歧',CFG.ALLY_MAX===4&&inviteFriend.toString().indexOf('队伍已满')>=0&&
   renderLobby.toString().indexOf('队伍已满')>=0&&showInvite.toString().indexOf('ALLIY')<0&&
   showInvite.toString().indexOf('CFG.ALLY_MAX')>=0&&crewTable().indexOf('船员编制')>=0&&
   document.querySelector('#hud [data-r="crew"]')!==null&&document.querySelector('#hud [data-r="cap"]')!==null,'含队长共 '+(CFG.ALLY_MAX+1)+' 人');
 add('BF9 · 改名 / 真人昵称统一 HTML 转义',typeof esc==='function'&&unitTitle.toString().indexOf('esc(')>=0&&
   renderLobby.toString().indexOf('esc(f.name)')>=0&&showLog.toString().indexOf('esc(x.t)')>=0&&
   esc('<b>')==='&lt;b&gt;','名字只影响称呼，不破坏布局');
 add('BF10 · 战败处置：释放 +2 声望 / 关押封顶 240 秒 +8 通缉',typeof showDispo==='function'&&
   dispoRel.toString().indexOf('S.rep+=2')>=0&&dispoJail.toString().indexOf('S.bounty+=8')>=0&&
   dispoSentence({bounty:0})===30&&dispoSentence({bounty:200})===240&&
   raidBattle.toString().indexOf('showDispo')>=0,'30+败者通缉×2，封顶 240 秒');
 /* ===== v56 BG1–BG12：港口驻守 ===== */
 add('BG1 · 过路费 = 人数×3 + 货值×6%，封顶 300 金且不超进港方金币 15%',
   CFG.GARRISON_TOLL_CREW===3&&CFG.GARRISON_TOLL_CARGO===.06&&CFG.GARRISON_TOLL_CAP===300&&CFG.GARRISON_TOLL_PAYER===.15&&
   tollBase(10,1000)===90&&tollCap(300)===45&&tollOf(10,1000,300)===45&&
   tollCap(10000)===300&&tollOf(120,5000,10000)===300&&tollOf(0,0,500)===0,
   '10人/1000货=90金；300金方封顶 45；10000金方仍封顶 300 金');
 add('BG2 · 收费涨通缉 = ceil(过路费÷15)（v72 加速），按份额分账不丢金',
   CFG.GARRISON_BOUNTY_DIV===15&&tollWanted(0)===0&&tollWanted(1)===1&&tollWanted(15)===1&&tollWanted(16)===2&&
   tollWanted(60)===4&&tollWanted(61)===5&&tollWanted(75)===5&&tollWanted(101)===7&&
   (()=>{const tm=[{id:'self',share:.6},{id:'a1',share:.3},{id:'a2',share:.1}];const p=splitByShares(101,tm);
    return p.reduce((a,x)=>a+x.amt,0)===101&&p[0].amt===61&&p[1].amt===30&&p[2].amt===10;})()&&
   (()=>{const tm=[{id:'self',share:.5},{id:'a1',share:.5}];return splitByShares(1,tm).reduce((a,x)=>a+x.amt,0)===1;})(),
   '15 金→1 点 · 16→2 点 · 60→4 点 · 75→5 点 · 101→7 点；101 金按 60/30/10 分账余数归旗舰');
 add('BG3 · 驻守可单人/整队（≤5 船），驻守中禁止出航与调队',
   typeof startSelfGarrison==='function'&&typeof garrisonStart==='function'&&typeof garrisonEnd==='function'&&
   CFG.ALLY_MAX+1===5&&garrisonShares.toString().indexOf('fleetShips()')>=0&&
   garrisonShares.toString().indexOf('powerShares')>=0&&sailTo.toString().indexOf('S.garrison')>=0&&
   lobbyAct.toString().indexOf('S.garrison')>=0,'驻守队份额取自 fleetShips/powerShares，最多 '+(CFG.ALLY_MAX+1)+' 船');
 add('BG4 · 进港遇好友驻守进入关隘卡：缴费 / 武力夺港 / 绕港三选一，夺港后再选驻不驻守',
   typeof openGateIfAny==='function'&&typeof renderGate==='function'&&
   renderGate.toString().indexOf("'gatePay'")>=0&&renderGate.toString().indexOf("'gateAssault'")>=0&&
   renderGate.toString().indexOf("'gateDetour'")>=0&&
   renderGate.toString().indexOf("'gateGarrisonHere'")>=0&&renderGate.toString().indexOf("'gateEnterOnly'")>=0&&
   (()=>{const bak=S;S=makeDefaultState();S.friends=[];S.demoMode=false;
    const f=registerRealPlayer('守港甲','渔村港');assignFriendGarrison(f,'渔村港');
    S.voyage={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now()-60000,at:Date.now(),sea:0,mins:10,wx:0};
    S.sailBack=false;
    const ok=openGateIfAny(),g=S.gate;
    const r=ok&&!!g&&g.owner===f.id&&g.port==='渔村港'&&g.toll===tollOf(partyCrewCount(),cargoWorthAt('渔村港'),S.gold);
    stopClock();S=bak;save();return r;})(),
   '抵达驻守港 → 关隘卡；应缴过路费与人数/货值/金币上限同源');
 add('BG5 · 缴费进港：金币转给驻守者且其通缉上涨；武力夺港复用合并舰队与指挥衰减',
   (()=>{const bak=S;S=makeDefaultState();S.demoMode=false;S.friends=[];
    const f=registerRealPlayer('守港乙','皇家港');assignFriendGarrison(f,'皇家港');f.gold=100;f.bounty=10;
    const pts=payFriendGarrison(f,75);
    const r=f.gold===175&&pts===tollWanted(75)&&f.bounty===10+pts&&tollWanted(75)===5;
    S=bak;save();return r;})()&&
   gatePay.toString().indexOf('payFriendGarrison')>=0&&gatePay.toString().indexOf('S.gold-=toll')>=0&&
   gateAssault.toString().indexOf('battleAgainst')>=0&&gateAssault.toString().indexOf('syncFriendCasualties')>=0&&
   gateAssault.toString().indexOf('clearFriendGarrison')>=0&&
   typeof gateBreach==='undefined'&&typeof gateChallenge==='undefined'&&
   battleAgainst.toString().indexOf('aggregateFleet')>=0&&battleAgainst.toString().indexOf('fleetShips')>=0,
   '75 金 → 驻守者 +75 金 / 通缉 +5；夺港走 aggregateFleet 指挥衰减，硬闯/换防已合并');
 add('BG6 · 绕港改航改目的地并重建航次事件/时间窗',
   typeof rerouteVoyage==='function'&&typeof routeInfo==='function'&&
   detourPort('渔村港','黑帆港')==='皇家港'&&detourPort('皇家港','黑帆港')==='东方商港'&&
   rerouteVoyage.toString().indexOf('routeInfo(')>=0&&rerouteVoyage.toString().indexOf('makeVoyageEvents')>=0&&
   rerouteVoyage.toString().indexOf('routeMates')>=0&&rerouteVoyage.toString().indexOf('at:now+sec*1000')>=0&&
   routeTo.toString().indexOf('routeInfo')>=0&&gateDetour.toString().indexOf('detourPort')>=0,
   '渔村被驻守 → 绕去皇家港；新航次重建事件与时间窗');
 add('BG7 · 武力夺港：打赢（或避战）港口归我，驻守与只进港由我选；硬闯/换防同一结果',
   typeof gateAssault==='function'&&typeof gateGarrisonHere==='function'&&typeof gateEnterOnly==='function'&&
   gateAssault.toString().indexOf('battleAgainst')>=0&&gateAssault.toString().indexOf('g.won=true')>=0&&
   gateAssault.toString().indexOf('S.stats.challenges')>=0&&finishCapture.toString().indexOf('S.garrison={port:port')>=0&&
   CFG.GARRISON_CHALLENGE_FAIL_MORALE===6&&CFG.GARRISON_CHALLENGE_WIN_MORALE===3&&
   CFG.LOSE_DUR===15&&fight.toString().indexOf('CFG.LOSE_DUR')>=0&&
   gateAssault.toString().indexOf('CFG.LOSE_DUR')>=0&&gateAssault.toString().indexOf('S.lossStreak')>=0&&
   gateAssault.toString().indexOf('imprison')<0&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.sta=100;S.gold=600;S.morale=70;S.ship.dur=100;S.bounty=45;
     S.crew=[captainUnit()];S.crew[0].tier=1;S.crew[0].alive=true;S.crew[0].hurt=true;/* v63：引擎真打后 1v1 不再必败，用重伤（可战 0）固定走战败分支 */S.cargo['粮食']=40;S.lossStreak=0;
     const f=registerRealPlayer('守港强','渔村港');f.state='port';f.place='渔村港';f.home='渔村港';
     f.crew=makeCrew(30,f.id);f.crew.forEach(u=>{u.tier=5;u.alive=true;u.hurt=false;});f.shipF=1.6;f.morale=85;f.speed=7;
     assignFriendGarrison(f,'渔村港');
     S.voyage={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now()-60000,at:Date.now(),sea:0,mins:10,wx:0,hops:1};
     S.sailBack=false;S.lobby=null;
     openGateIfAny();gateAssault();
     const g=S.gate;
     ok=!!g&&g.tried===true&&!g.won&&S.jail===null&&S.port==='黑帆港'&&!!f.garrison&&
      S.ship.dur===100-CFG.LOSE_DUR&&S.morale===70&&(S.lossStreak||0)===1&&
      !S.stats.challenges&&g.msg.indexOf('直接释放')>=0&&g.msg.indexOf('不坐牢')>=0&&g.msg.indexOf('士气')<0;
    }catch(e){ok=false;}
    S=bak;save();return ok;})()&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.sta=100;S.gold=600;S.morale=70;S.ship.dur=100;
     S.crew=makeCrew(40,'self');S.crew.forEach(u=>{u.tier=5;u.alive=true;u.hurt=false;});
     S.cargo['粮食']=40;
     const f=registerRealPlayer('守港丙','渔村港');f.state='port';f.place='渔村港';f.home='渔村港';
     f.crew=makeCrew(1,f.id);f.crew.forEach(u=>{u.tier=1;u.alive=true;u.hurt=false;});f.shipF=.8;f.morale=30;f.speed=3;
     assignFriendGarrison(f,'渔村港');
     S.voyage={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now()-60000,at:Date.now(),sea:0,mins:10,wx:0,hops:1};
     S.sailBack=false;S.lobby=null;
     const c0=S.stats.challenges||0;openGateIfAny();gateAssault();
     const cap=!!(S.gate&&S.gate.won)&&!f.garrison&&S.stats.challenges===c0+1&&S.garrison===null&&
      S.port==='黑帆港'&&S.gate.tried!==true&&
      document.querySelector('#page-voyage [data-act="gateGarrisonHere"]')!==null&&
      document.querySelector('#page-voyage [data-act="gateEnterOnly"]')!==null;
     gateEnterOnly();
     const noGar=S.gate===null&&S.port==='渔村港'&&S.page==='port'&&S.garrison===null&&S.voyage===null;
     S.port='黑帆港';S.sta=100;S.gold=600;S.morale=70;S.ship.dur=100;
     const g2=registerRealPlayer('守港丁','渔村港');g2.state='port';g2.place='渔村港';g2.home='渔村港';
     g2.crew=makeCrew(1,g2.id);g2.crew.forEach(u=>{u.tier=1;u.alive=true;u.hurt=false;});g2.shipF=.8;g2.morale=30;g2.speed=3;
     assignFriendGarrison(g2,'渔村港');
     S.voyage={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now()-60000,at:Date.now(),sea:0,mins:10,wx:0,hops:1};
     S.sailBack=false;S.lobby=null;
     openGateIfAny();gateAssault();
     const won2=!!(S.gate&&S.gate.won);
     gateGarrisonHere();
     const yesGar=won2&&S.gate===null&&S.port==='渔村港'&&S.page==='port'&&!!S.garrison&&
      S.garrison.port==='渔村港'&&S.garrison.team.some(x=>x.id==='self')&&!g2.garrison;
     ok=cap&&noGar&&yesGar;
    }catch(e){ok=false;}
    S=bak;save();return ok;})(),
   '强兵夺弱守 → 夺港成功但不自动驻守；选不驻守只进港，选驻守才建队；'+
   '夺港败 → 耐久 −15 / 连败+1 / 不扣士气 / 直接释放不坐牢（守军保留）');
 add('BG8 · 驻守者离线按时间戳补算（上限 12 周期），好友驻守到期自动撤守',
   (()=>{const bak=S;S=makeDefaultState();S.demoMode=true;S.port='黑帆港';S.gold=100;S.bounty=45;
    startSelfGarrison('黑帆港');
    const g=S.garrison;g.next=Date.now()-CFG.GARRISON_PERIOD*1000*(CFG.GARRISON_OFFLINE_CAP+5);
    tickGarrison();
    const r=g.cycles===CFG.GARRISON_OFFLINE_CAP&&g.tolls===CFG.GARRISON_OFFLINE_CAP&&g.next>Date.now()&&S.gold>100;
    S=bak;save();return r;})()&&
   tickGarrison.toString().indexOf('GARRISON_OFFLINE_CAP')>=0&&tickGarrison.toString().indexOf('g.next')>=0&&
   tickFriends.toString().indexOf('驻守期满')>=0&&driftFriends.toString().indexOf('garrison')>=0&&
   render.toString().indexOf('tickGarrison()')>=0&&typeof armGarrison==='function',
   '离线 17 周期只补算 12 周期并续排下期；好友驻守按 until 到期');
 add('BG9 · 整队驻守按战力份额分金币与通缉点，余数归旗舰',
   (()=>{const bak=S;S=makeDefaultState();S.demoMode=true;S.port='黑帆港';S.gold=0;S.bounty=0;
    const tm=[{id:'self',share:.5},{id:'ally1',share:.3},{id:'ally2',share:.2}];
    S.garrison={port:'黑帆港',leader:'self',at:Date.now(),next:Date.now()+40000,cycles:0,tolls:0,
     tollGold:0,wanted:0,suppress:null,team:tm};
    const f1=friendById('ally1'),f2=friendById('ally2');f1.gold=10;f2.gold=10;
    paySelfGarrisonToll(101);
    const wp=splitByShares(tollWanted(101),tm);
    const r=S.gold===51&&f1.gold===40&&f2.gold===30&&S.bounty===wp[0].amt&&
     (f1.bounty||0)===45+wp[1].amt&&(f2.bounty||0)===45+wp[2].amt&&
     S.garrison.tolls===1&&S.garrison.tollGold===101&&S.garrison.wanted===tollWanted(101);
    S=bak;save();return r;})()&&splitByShares.toString().indexOf("x.id==='self'")>=0,
   '101 金按 50/30/20 分：旗舰 51 / 30 / 20，通缉点同权分账');
 add('BG10 · 驻守清剿触发（v76）：通缉 ≥80 每 5 分钟周期 35% 概率（不会次次都来） / 强度随通缉档与波次 / 击退涨 12 通缉 / 弃守改逃跑',
   CFG.GARRISON_SUPPRESS_WANTED===80&&CFG.GARRISON_SUPPRESS_CHANCE===.35&&CFG.GARRISON_PERIOD===300&&
   CFG.GARRISON_RAID_B1===undefined&&CFG.GARRISON_RAID_B2===undefined&&CFG.GARRISON_RAID_GAP1===undefined&&
   CFG.GARRISON_RAID_BASE_MULT===1&&CFG.GARRISON_RAID_STEP_MULT===.12&&CFG.GARRISON_RAID_MAX_MULT===1.9&&
   CFG.GARRISON_RAID_WAVE_WANTED===12&&CFG.GARRISON_AUTO_WAIT===30&&
   typeof raidGapSec==='undefined'&&typeof rescheduleRaid==='undefined'&&typeof raidTry==='function'&&
   raidTier(44)===0&&raidTier(45)===1&&raidTier(89)===1&&raidTier(90)===2&&raidTier(270)===6&&raidTier(900)===6&&
   Math.abs(raidMult(1,0)-1)<1e-9&&Math.abs(raidMult(3,0)-1.24)<1e-9&&Math.abs(raidMult(6,0)-1.6)<1e-9&&
   Math.abs(raidMult(6,1)-1.72)<1e-9&&Math.abs(raidMult(6,3)-1.9)<1e-9&&Math.abs(raidMult(3,5)-1.84)<1e-9&&
   raidLoot(0,function(){return 0;})===30&&raidLoot(0,function(){return .999;})===60&&raidLoot(1,function(){return 0;})===15&&
   raidLoot(1,function(){return .999;})===30&&raidLoot(2,function(){return 1;})===0&&
   raidTry.toString().indexOf('GARRISON_SUPPRESS_CHANCE')>=0&&raidTry.toString().indexOf('garrsup|')>=0&&raidTry.toString().indexOf('g.gid')>=0&&garrisonAbandon.toString().indexOf('g.gid')>=0&&raidFoe.toString().indexOf('g.gid')>=0&&startSelfGarrison.toString().indexOf('gid:S.stats.garrisons')>=0&&finishCapture.toString().indexOf('gid:S.stats.garrisons')>=0&&
   typeof raidFoe==='function'&&typeof raidRetreatPct==='function'&&typeof armSuppress==='function'&&typeof finishRaid==='function'&&
   typeof suppressFine==='undefined'&&
   tickGarrison.toString().indexOf('raidTry(g)')>=0&&tickGarrison.toString().indexOf('openRaid')>=0&&
   tickGarrison.toString().indexOf('raidGapSec')<0&&tickGarrison.toString().indexOf('raidDue')<0&&
   finishRaid.toString().indexOf('g.wave=(g.wave||0)+1')>=0&&finishRaid.toString().indexOf('g.suppress=null')>=0&&
   endRaidNoFight.toString().indexOf('g.suppress=null')>=0&&
   garrisonFight.toString().indexOf('raidFoe')>=0&&garrisonFight.toString().indexOf('finishRaid')>=0&&
   garrisonAutoFight.toString().indexOf('raidFoe')>=0&&garrisonAutoFight.toString().indexOf('raidLoot')>=0&&
   garrisonAbandon.toString().indexOf('raidRetreatPct')>=0&&garrisonAbandon.toString().indexOf('suppressFine')<0&&
   renderPort.toString().indexOf('supCd')>=0&&renderPort.toString().indexOf('GARRISON_AUTO_WAIT')>=0&&
   renderPort.toString().indexOf('GARRISON_SUPPRESS_CHANCE')>=0&&renderPort.toString().indexOf('raidGapSec')<0&&
   renderPort.toString().indexOf('raidRetreatPct')>=0&&armGarrison.toString().indexOf('armSuppress')>=0&&
   (()=>{const bak=S;let r=false;try{
     /* 固定 35%：统计 400 周期命中率；400 通缉时同种子同命中率（不会变 100%） */
     let hit=0;for(let c=1;c<=400;c++){if(PRNG(seedFor('garrsup|黑帆港|0|'+c))()<CFG.GARRISON_SUPPRESS_CHANCE)hit++;}
     const rateOk=hit>=116&&hit<=164;   /* 期望 140，允许 ±24 */
     S=makeDefaultState();S.port='黑帆港';S.bounty=79;S.gold=500;S.sta=100;S.jail=null;
     const lowNo=raidTry({port:'黑帆港',cycles:1})===false;
     S.bounty=400;let hiHit=0;for(let c=1;c<=400;c++){if(PRNG(seedFor('garrsup|黑帆港|0|'+c))()<CFG.GARRISON_SUPPRESS_CHANCE)hiHit++;}
     const hiSame=hiHit===hit&&hiHit<400&&hiHit>=116&&hiHit<=164;
     /* 在线周期：≥80 入场也不预排；只在本周期掷中时出卡（30 秒倒计时） */
     S.bounty=90;S.gold=500;
     S.crew.forEach(u=>{if(!u.captain){u.tier=5;u.hurt=false;}});
     startSelfGarrison('黑帆港');
     const g=S.garrison;
     const noSched=!!g&&g.raidDue===undefined&&g.raidAt===undefined&&g.wave===0&&g.raidN===0&&!g.suppress&&typeof g.gid==='number'&&g.gid>=1;
     /* 找第一个掷中的周期 c：设 cycles=c-1 再 next=now-1 → 本周期结算后 g.cycles=c（种子带本次驻守 gid） */
     let cHit=0;for(let c=1;c<=80;c++){if(PRNG(seedFor('garrsup|黑帆港|'+g.gid+'|'+c))()<CFG.GARRISON_SUPPRESS_CHANCE){cHit=c;break;}}
     g.cycles=cHit-1;g.next=Date.now()-1;tickGarrison();
     const sup=g.suppress;
     const card=!!sup&&sup.T===raidTier(S.bounty)&&Math.abs(sup.mult-raidMult(sup.T,0))<1e-9&&sup.wave===0&&sup.idx===0&&
       sup.due>Date.now()&&sup.due<=Date.now()+CFG.GARRISON_AUTO_WAIT*1000+50&&sup.pinned===false;
     armGarrison();const armed=_suppressTimer!==null&&_suppressTick!==null;
     stopGarrisonTimer();
     const fo=raidFoe(g),m=Math.round(combatPower(fo.foe,0,'B')),pa=Math.round(combatPower(selfSide(),0,'A'));
     const multOk=m>=Math.round(pa*.88)&&m<=Math.round(pa*1.25);
     const pct=raidRetreatPct();const pOk=pct>0&&pct<=CFG.RETREAT_CAP;
     const T0=sup.T,m0=raidMult(T0,0);
     sup.mult=.5;   /* 夹具：压低本波强度 → 稳胜，验证清卡后不排程 */
     garrisonFight();
     const after=!!S.garrison&&!S.garrison.suppress&&S.garrison.wave===1&&S.garrison.raidN===1&&
       S.garrison.raidDue===undefined&&S.garrison.raidAt===undefined;
     const grow=raidMult(raidTier(S.bounty),1)>m0;
     r=rateOk&&lowNo&&hiSame&&noSched&&cHit>0&&card&&armed&&multOk&&pOk&&fo.foe.espeed===6.0&&after&&grow;
     S.garrison=null;stopGarrisonTimer();
   }catch(e){r=false;}S=bak;try{save();}catch(e){}return r;})(),
   '周期 300s；≥80 每周期 35% 概率清剿（400 周期 ≈140 次；400 通缉同概率、绝不 100%）；强度 1.0+0.12(T−1+波次) 封顶 1.9；种子绑定本次驻守 gid（撤守重驻守不复现旧序列）；击退后只清卡不排程；30 秒倒计时；逃跑按海战公式');
 add('BG11 · 演示名册初始有驻守者，好友列表标「驻守中」且不可邀请',
   (()=>{const fs=makeFriends();const g=fs.filter(x=>x.garrison&&x.garrison.port===x.place);
    return g.length>=2&&g.every(x=>x.garrison.until>Date.now());})()&&
   makeFriends.toString().indexOf('CFG.GARRISON_FRIEND_SEC')>=0&&
   registerRealPlayer.toString().indexOf('garrison:null')>=0&&
   renderLobby.toString().indexOf('驻守中')>=0&&
   inviteFriend.toString().indexOf('f.garrison')>=0&&showInvite.toString().indexOf('f.garrison')>=0&&
   routeMates.toString().indexOf('!f.garrison')>=0,
   '渔村港 / 皇家港 各 1 位驻守；邀人与同航线相遇都会跳过驻守者');
 add('BG12 · 旧档迁移补齐驻守/关隘字段，无驻守时原行为不变',
   migrate.toString().indexOf('st.garrison')>=0&&migrate.toString().indexOf('st.gate')>=0&&
   migrate.toString().indexOf('f.garrison')>=0&&
   (()=>{const st=makeDefaultState();delete st.garrison;delete st.gate;
    st.friends.forEach(f=>{delete f.garrison;delete f.bounty;});
    const m=migrate(st);
    const base=m.garrison===null&&m.gate===null&&m.friends.every(f=>f.garrison===null&&typeof f.bounty==='number');
    const v={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now()-60000,at:Date.now(),sea:0,mins:10,wx:0,hops:1};
    const st2=makeDefaultState();st2.voyage=v;
    st2.gate={port:'渔村港',owner:'nobody',name:'甲',from:'黑帆港',toll:10,won:true,winKind:'击溃',msg:''};
    const m2=migrate(st2);
    const st3=makeDefaultState();const ff=st3.friends[2];assignFriendGarrison(ff,'渔村港');st3.voyage=v;
    st3.gate={port:'渔村港',owner:ff.id,name:ff.name,from:'黑帆港',toll:10,chTried:true,msg:''};
    const m3=migrate(st3);
    return base&&!!m2.gate&&m2.gate.won===true&&!!m3.gate&&m3.gate.tried===true&&m3.gate.chTried===undefined;})()&&
   makeDefaultState.toString().indexOf('garrison:null')>=0&&makeDefaultState.toString().indexOf('gate:null')>=0,
   '旧存档自动补 null 字段，不改变已有名册与在港状态');
 add('BG13 · 离线积压周期的海军清剿自动开战：掷中清剿且败则清空驻守并延迟入狱（不挂卡等人）',
   typeof garrisonAutoFight==='function'&&typeof scheduleAutoJail==='function'&&
   CFG.GARRISON_AUTO_AFTER===5&&tickGarrison.toString().indexOf('garrisonAutoFight(g)')>=0&&
   tickGarrison.toString().indexOf('GARRISON_AUTO_AFTER')>=0&&garrisonAutoFight.toString().indexOf('scheduleAutoJail()')>=0&&
   garrisonAutoFight.toString().indexOf('imprison()')<0&&
   (()=>{const bak=S;S=makeDefaultState();S.port='黑帆港';S.demoMode=false;S.friends=[];S.gold=500;S.bounty=90;S.sta=100;
    S.crew=[captainUnit()];S.crew[0].tier=1;S.crew[0].alive=true;S.crew[0].hurt=true;/* 可战 0 → 固定走战败分支 */
    let r=false;
    startSelfGarrison('黑帆港');
    /* 找离线积压周期的下一周期会掷中清剿（g.cycles 结算后 = c；种子带本次驻守 gid） */
    let cHit=0;for(let c=1;c<=80;c++){if(PRNG(seedFor('garrsup|黑帆港|'+S.garrison.gid+'|'+c))()<CFG.GARRISON_SUPPRESS_CHANCE){cHit=c;break;}}
    S.garrison.cycles=cHit-1;
    S.garrison.next=Date.now()-CFG.GARRISON_PERIOD*1000-5000;  /* 落后一个周期 → 离线/后台积压（>5 秒） */
    tickGarrison();
    r=cHit>0&&S.garrison===null&&S.stats.suppressLoss===1&&S.jail===null&&_autoJailTimer!==null&&
      S.log.some(x=>x.t&&x.t.indexOf('离线自动')>=0&&x.t.indexOf('战败')>=0);
    if(_autoJailTimer){clearTimeout(_autoJailTimer);_autoJailTimer=null;}
    S=bak;save();return r;})()&&
   reset.toString().indexOf('_autoJailTimer')>=0&&imprison.toString().indexOf('_autoJailTimer')>=0&&
   renderPort.toString().indexOf('自动迎战')>=0&&armSuppress.toString().indexOf('garrisonFight()')>=0,
   '离线积压周期掷中清剿则自动开战，败则驻守清空+排队入狱；在线清剿卡 30 秒到点自动迎战');
 add('BG14 · V75 清剿实战：击退 → 通缉 +12 / 波次 +1 / 下波更强 / 缴获递减；弃守逃跑成败按概率判定（失败被咬住）',(()=>{
   const bak=S;let r=false;
   try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.port='黑帆港';S.gold=500;S.bounty=90;S.sta=100;S.jail=null;
     S.crew.forEach(u=>{if(!u.captain){u.tier=5;u.hurt=false;}});
     startSelfGarrison('黑帆港');
     let c1=0;for(let c=1;c<=80;c++){if(PRNG(seedFor('garrsup|黑帆港|'+S.garrison.gid+'|'+c))()<CFG.GARRISON_SUPPRESS_CHANCE){c1=c;break;}}
     const g=S.garrison;g.cycles=c1-1;g.next=Date.now()-1;tickGarrison();
     const sup0=g&&g.suppress;
     if(!sup0){S=bak;return false;}
     const T0=sup0.T,w0=S.bounty,goldB=S.gold,m0=raidMult(T0,0);
     sup0.mult=.5;   /* 巡检夹具：压低本波清剿强度（一次性），稳定验证「击退」记账分支 */
     garrisonFight();
     const won=!!S.garrison&&!S.garrison.suppress&&S.garrison.wave===1&&S.garrison.raidN===1&&
       S.bounty===w0+CFG.GARRISON_RAID_WAVE_WANTED&&S.gold>=goldB+CFG.GARRISON_RAID_LOOT0&&S.gold<=goldB+CFG.GARRISON_RAID_LOOT0*2;
     const g1=S.garrison;
     const grow=won&&raidMult(T0,1)>m0;
     /* 第二波：再找下一个掷中的周期（往后找种子）→ 在线出卡 → 弃守逃跑（按骰子结果分支断言） */
     let fleeOk=false,pinOk=false;
     if(g1){
       const c0=g1.cycles||0;let c2=0;
       for(let c=c0+1;c<=c0+120;c++){if(PRNG(seedFor('garrsup|黑帆港|'+g1.gid+'|'+c))()<CFG.GARRISON_SUPPRESS_CHANCE){c2=c;break;}}
       g1.cycles=c2-1;g1.next=Date.now()-1;tickGarrison();
       const sup2=g1.suppress;
       if(sup2&&sup2.idx===1){
         const p=raidRetreatPct(),roll=PRNG(seedFor('garrflee|'+g1.port+'|'+(g1.gid||0)+'|1'))();
         const mor=S.morale,gold2=S.gold;
         garrisonAbandon();
         if(roll<p){
           fleeOk=!S.garrison&&S.gold===gold2&&S.morale===mor;
         }else{
           pinOk=!!S.garrison&&!!S.garrison.suppress&&S.garrison.suppress.pinned===true&&
             S.morale===Math.max(20,mor-CFG.RETREAT_FAIL_MORALE);
           if(pinOk){
             /* 被咬住后再点弃守：无效；仍须迎战 */
             const gold3=S.gold;garrisonAbandon();
             pinOk=!!S.garrison&&!!S.garrison.suppress&&S.garrison.suppress.pinned===true&&S.gold===gold3;
             garrisonFight(); /* 迎战后离开清剿态（胜保留 / 败坐牢） */
             pinOk=pinOk&&!(S.garrison&&S.garrison.suppress);
           }
         }
       }
     }
     r=won&&grow&&(fleeOk||pinOk);
     S.garrison=null;stopGarrisonTimer();
   }catch(e){r=false;}
   S=bak;try{save();}catch(e){}return r;})()&&
   garrisonAbandon.toString().indexOf('garrflee|')>=0&&finishRaid.toString().indexOf('rescheduleRaid')<0&&
   raidLoot.toString().indexOf('GARRISON_RAID_LOOT0')>=0,
   '击退：通缉 +12、wave+1、raidN+1、缴获 30–60；第二波 idx=1 强度更高；逃跑成功撤守不扣金、失败 pinned 只能迎战');
 /* ===== v60：海军三档 / 盲选事件 / 结果卡 / 船表逐级递增 ===== */
 add('CG1 · 海军三档按钮：<80 打招呼放行 / 80–129 给钱了事 / ≥130 只剩迎击·逃跑·投降',
   CFG.NAVY_GREET_MAX===80&&CFG.NAVY_BRIBE_MAX===130&&typeof navyBand==='function'&&
   navyBand(0)===0&&navyBand(79)===0&&navyBand(80)===1&&navyBand(129)===1&&navyBand(130)===2&&navyBand(150)===2&&
   typeof navyGreet==='function'&&typeof navyPay==='function'&&
   renderBattle.toString().indexOf("btn('打招呼 · 放行','navyGreet')")>=0&&
   renderBattle.toString().indexOf("btn('给钱了事 · '+pay+' 金','navyPay'")>=0&&
   renderBattle.toString().indexOf("btn('逃跑 · '+pct+'%','retreat')")>=0&&
   renderBattle.toString().indexOf('已被咬住，只能迎击或投降')>=0&&
   renderBattle.toString().indexOf("btn('交涉 −'+parleyCost()")>=0&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.gold=500;S.bounty=10;
     S.encounter={kind:'海军巡逻',T:0,pinned:false,easyOut:true,espeed:6,enemy:buildSide(makeCrew(6,'cg1a'),6,1,50,4)};
     save();go('battle');render();const b=document.getElementById('page-battle');
     const h1=b.innerHTML;
     S.bounty=100;const pay100=navyPayCost();render();const h2=b.innerHTML;
     S.bounty=140;render();const h3=b.innerHTML;
     ok=h1.indexOf('打招呼 · 放行')>=0&&h1.indexOf('给钱了事')<0&&h1.indexOf('交涉')<0&&h1.indexOf('弃货保船')<0&&h1.indexOf('绕开（保底）')<0&&h1.indexOf('投降')>=0&&
       h2.indexOf('给钱了事 · '+pay100+' 金')>=0&&h2.indexOf('打招呼')<0&&h2.indexOf('交涉')<0&&h2.indexOf('投降')>=0&&
       h3.indexOf('给钱了事')<0&&h3.indexOf('打招呼')<0&&h3.indexOf('迎击')>=0&&h3.indexOf('逃跑')>=0&&h3.indexOf('投降')>=0;
    }catch(e){ok=false;}
    S=bak;save();go(S.page||'port');render();return ok;})()&&
   true,
   '0–79 免费放行 / 80–129 给钱 / ≥130 只剩迎击·逃跑·投降；非海军遭遇按钮不变');
 add('CG2 · 给钱了事 30 + 通缉×0.8 + 货值×3%；打招呼与给钱都直接放行',
   CFG.NAVY_BRIBE_BASE===30&&CFG.NAVY_BRIBE_WANTED===.8&&CFG.NAVY_BRIBE_CARGO===.03&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.cargo['粮食']=0;
     S.bounty=80;const c80=navyPayCost();S.bounty=129;const c129=navyPayCost();
     S.bounty=100;S.cargo['粮食']=10;const c10=navyPayCost();
     const priceOk=c80===94&&c129===133&&c10>=111;
     const mk=()=>{S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:Date.now(),at:Date.now()+60000,
        fleet:1,mates:[],npcs:[],events:[]};
      S.encounter={kind:'海军巡逻',T:0,pinned:false,enemy:buildSide(makeCrew(6,'cg2'),6,1,50,4)};S.lastReport=null;};
     S.cargo['粮食']=0;S.gold=600;S.bounty=10;mk();navyGreet();
     const g1=S.gold===600&&S.encounter===null&&S.port==='渔村港';
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:Date.now(),at:Date.now()+60000,
      fleet:1,mates:[],npcs:[],events:[]};
     S.encounter={kind:'海军巡逻',T:0,pinned:false,enemy:buildSide(makeCrew(6,'cg2b'),6,1,50,4)};S.lastReport=null;
     S.gold=600;S.bounty=100;const c=navyPayCost();navyPay();
     const p2=S.gold===600-c&&S.encounter===null;
     S.encounter={kind:'海军巡逻',T:0,pinned:false,enemy:buildSide(makeCrew(6,'cg2c'),6,1,50,4)};S.lastReport=null;
     S.gold=600;S.bounty=140;navyGreet();navyPay();
     const p3=S.gold===600&&S.encounter!==null;
     ok=priceOk&&g1&&p2&&p3;
    }catch(e){ok=false;}
    S=bak;save();go(S.page||'port');render();return ok;})(),
   '80 空舱 94 金 / 129 空舱 133 金；≥130 两个键都不再生效');
 add('CG3 · 航线海军 NPC 卡同三档：<80 打招呼 / 80–129 给钱 / ≥130 投降 + 逃跑 + 迎击',
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.bounty=10;
     S.voyage={from:'黑帆港',to:'渔村港',mates:[],npcs:[{name:'巡官·褐鲨',tag:'海军巡逻',kind:'navy',crew:9,shipF:1}],events:[]};
     const ev={i:0,type:'npc',npc:0,seed:'cg3'};
     const t1=eventCard(ev).opts.map(o=>o.t).join('|');
     S.bounty=90;const t2=eventCard(ev).opts.map(o=>o.t).join('|');
     S.bounty=140;const t3=eventCard(ev).opts.map(o=>o.t).join('|');
     ok=t1==='打招呼|逃跑|⚔ 迎击'&&t2.indexOf('给钱了事 · ')==0&&t2.indexOf('逃跑')>=0&&t2.indexOf('迎击')>=0&&
       t3==='投降|逃跑|⚔ 迎击';
    }catch(e){ok=false;}
    S=bak;return ok;})()&&eventCard.toString().indexOf("p.kind==='navy'")>=0&&vevent.toString().indexOf("p.kind==='navy'")>=0,
   '海军 NPC 不再全档「打招呼 · 声望 +2」；三档与随机遭遇一致');
 add('CG4 · 通缉 ≥150 必遇缉盗舰保留，卡面只留迎击 / 投降 / 逃跑（弃货求饶删除）',
   CFG.WANTED_NAVY_GUILD===150&&typeof navyCardFoe==='function'&&typeof navyCardTier==='function'&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.bounty=150;S.gold=200;
     S.voyage={from:'黑帆港',to:'渔村港',mates:[],npcs:[],events:[]};
     const c=eventCard({i:0,type:'navy',seed:'cg4'});
     ok=c.opts.map(o=>o.t).join('|')==='⚔ 迎击|投降|逃跑'&&c.desc.indexOf('没收')<0&&c.desc.indexOf('通缉再 +6')<0&&c.desc.indexOf('弃货')<0;
    }catch(e){ok=false;}
    S=bak;return ok;})()&&
   sailTo.toString().indexOf('WANTED_NAVY_GUILD')>=0&&vevent.toString().indexOf("ev.type==='navy'")>=0&&
   vevent.toString().indexOf('弃货求饶')<0,
   '中段保底卡照旧；不再预告结果，也不再有弃货求饶');
 add('CG5 · 随机事件 6 → 12 类，新增 6 类都有盲选卡与结算分支',
   EV_TYPES.length===12&&['derelict','whales','wreck','signal','albatross','isle'].every(t=>EV_TYPES.indexOf(t)>=0)&&
   ['derelict','whales','wreck','signal','albatross','isle'].every(t=>eventCard.toString().indexOf("'"+t+"'")>=0&&vevent.toString().indexOf("'"+t+"'")>=0),
   EV_TYPES.length+' 类：'+EV_TYPES.join(' / '));
 add('CG6 · 事件盲选：选项只写动作不预告结果；选完先出结果卡、点继续再走',
   ['放行 · 声望','捞粮食 +','捞木材 +','捡钱 +','举报 · 声望','观测海图 · 体力','低价买 2 货','加速冲过 · 体力','交易 −80 金换','换 2 货','没收 25% 货'].every(x=>eventCard.toString().indexOf(x)<0)&&
   eventCard.toString().indexOf('派人探查')>=0&&eventCard.toString().indexOf('下叉捕鲸')>=0&&
   eventCard.toString().indexOf('靠过去做买卖')>=0&&eventCard.toString().indexOf('撒把干粮')>=0&&
   eventCard.toString().indexOf('登岛看看')>=0&&
   vevent.toString().indexOf('S.voyage.reveal=msg')>=0&&vevent.toString().indexOf('toast(msg)')<0&&
   vevent.toString().indexOf('if(S.voyage.reveal)return;')>=0&&
   typeof evAck==='function'&&typeof pullNextEvent==='function'&&
   renderSailing.toString().indexOf('v.reveal')>=0&&renderSailing.toString().indexOf("'evAck'")>=0&&
   armVoyage.toString().indexOf('S.voyage.reveal')>=0&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.page='voyage';
     const t=Date.now();
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:t,at:t+60000,fleet:1,mates:[],npcs:[],
      events:[{i:0,type:'calm',at:t-1,done:false,seed:'cg6'}],reveal:'船长把结果写在了航程上'};
     render();
     const pg=document.getElementById('page-voyage').innerHTML;
     const shown=pg.indexOf('船长把结果写在了航程上')>=0&&pg.indexOf('继续航行')>=0;
     evAck();
     const ng=S.voyage?S.voyage.events[0].at-Date.now():-1;
     ok=shown&&S.voyage&&S.voyage.reveal==null&&ng>3000&&ng<=CFG.EVENT_PULL_WAIT*1000+60;
    }catch(e){ok=false;}
    S=bak;save();go(S.page||'port');render();return ok;})(),
   '选完显示结果卡 + 继续航行；结果未确认前航程钟暂停');
 add('CG7 · 事件总数不再泄露：出航/绕港/航行/抵达文案都不写「N 个事件 / 尚有」',
   sailTo.toString().indexOf('个事件')<0&&rerouteVoyage.toString().indexOf('个事件')<0&&
   renderSailing.toString().indexOf('个事件')<0&&renderSailing.toString().indexOf('尚有')<0&&
   arrive.toString().indexOf('个事件')<0&&arrive.toString().indexOf('有些海上事件')>=0,
   '玩家只看到「剩余 X 秒」和逐张出现的事件卡');
 add('CG8 · 每趟事件数量浮动（60s 约 3–5 / 90s 约 5–7，封顶 8），间隔抖动、同类最多 2 张',
   CFG.EVENT_MAX===8&&CFG.EVENT_BASE_SEC===14&&CFG.EVENT_SPREAD===1&&CFG.EVENT_MIN===3&&
   CFG.EVENT_JITTER===.2&&CFG.EVENT_REPEAT_CAP===2&&
   (()=>{const a=[],b=[];for(let i=0;i<40;i++){a.push(eventCount(60,'cg8a'+i));b.push(eventCount(90,'cg8b'+i));}
    const hiA=Math.max.apply(null,a),loA=Math.min.apply(null,a),hiB=Math.max.apply(null,b),loB=Math.min.apply(null,b);
    const bg=makeVoyageEvents('cg8rep',12,5,[],[]),cnt={};
    bg.forEach(e=>{cnt[e.type]=(cnt[e.type]||0)+1;});
    const capOk=Object.keys(cnt).every(k=>cnt[k]<=2);
    return loA>=CFG.EVENT_MIN&&hiA<=CFG.EVENT_MAX&&loB>=CFG.EVENT_MIN&&hiB<=CFG.EVENT_MAX&&
      hiA-loA>=2&&new Set(a).size>=3&&hiB>=7&&loB<=5&&capOk;})()&&
   rerouteVoyage.toString().indexOf('eventCount(sec,S.salt)')>=0&&sailTo.toString().indexOf('eventCount(sec,S.salt)')>=0,
   '60s / 90s 数量随机浮动、封顶 '+CFG.EVENT_MAX+'、同类 ≤2');
 add('CG9 · 四级船 9 项数据逐级严格递增，航速 7.0 / 7.2 / 7.4 / 7.6',
   ['rep','cost','cap','heroes','dur','cannon','armor','hold','speed'].every(k=>SHIPS.every((x,i)=>i===0||x[k]>SHIPS[i-1][k]))&&
   SHIPS.map(x=>x.speed).join('/')==='7/7.2/7.4/7.6',
   '航速每级 +0.2；旗舰总速差 +8.6%，对海军撤离加成 +9.6%');
 add('CG10 · 无人船「派人探查」真死一名最低阶水手；无视无事；结果走揭晓卡',
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.gold=100;S.cargo={};
     GOODS.forEach(g=>S.cargo[g]=0);
     S.crew=[captainUnit()].concat(makeCrew(3,'cg10'));S.crew[1].tier=1;S.crew[2].tier=3;S.crew[3].tier=2;
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:Date.now(),at:Date.now()+60000,
      fleet:1,mates:[],npcs:[],events:[{i:0,type:'derelict',at:Date.now()-1,done:false,seed:'cg10'}]};
     const alive0=S.crew.filter(u=>u.alive).length,lowId=S.crew[1].id;
     vevent('0:1');
     const gone=S.crew.filter(u=>u.id===lowId).length===0,rev=S.voyage.reveal||'';
     ok=S.voyage.events[0].done&&gone&&S.crew.filter(u=>!u.alive).length===0&&rev.indexOf('阵亡')>=0&&rev.indexOf('探查')>=0&&
       S.crew.filter(u=>u.alive).length===alive0-1&&vevent.toString().indexOf('S.crew=S.crew.filter(u=>u!==w)')>=0;
     S.voyage.reveal=null;
     S.voyage.events=[{i:0,type:'derelict',at:Date.now()-1,done:false,seed:'cg10b'}];
     const g0=S.gold,d1=S.crew.length;
     vevent('0:0');
     ok=ok&&S.crew.length===d1&&S.gold===g0&&!!S.voyage.reveal;
    }catch(e){ok=false;}
    S=bak;save();go(S.page||'port');render();return ok;})()&&
   vevent.toString().indexOf('pickSailor()')>=0&&vevent.toString().indexOf('markHurt(cap')>=0,
   '最低阶水手阵亡并带回少量金货；无普通水手时改船长重伤');
  add('CG11 · V98 缉盗舰：悬赏 150+ 按绝对线 E(T) 派同档混编队；悬赏 ≥570 改「制裁缉盗舰」= 镜像己方整队',
   typeof navyCardFoe==='function'&&typeof navyCardTier==='function'&&typeof navyCardCrew==='function'&&
   CFG.NAVY_CARD_CREW_BASE===6&&CFG.NAVY_CARD_CREW_PER===25&&CFG.NAVY_CARD_CREW_MAX===40&&
   CFG.NAVY_CARD_TIER_MAX===5&&CFG.V98_BOUNTY_TOP===570&&
   CFG.V98_SANC_MULT_W===.9&&CFG.V98_SANC_MULT_E===1.05&&CFG.V98_SANC_MULT_S===1.12&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.heroes=[];S.salt=3;S.ship=shipData('sloop');
     S.crew=[captainUnit()].concat(makeCrew(11,'cg11a'));
     S.bounty=300;const T=threatOf('海军巡逻'),ev1={i:0,type:'navy',seed:'cg11a'},ti1=navyCardTier(ev1),f1=navyCardFoe(ev1);
     const want1=v98E(T)*ti1.mult,p1=combatPower(f1,0,'A');
     const ok1=Math.abs(p1-want1)/want1<.01&&f1.roster.length===v98Recipe(Math.round(T)).n&&
       ['weak','even','strong'].indexOf(ti1.key)>=0&&ti1.label===tierLabel(ti1.key,'navyCard');
     S.ship=shipData('frigate');S.crew=[captainUnit()].concat(makeCrew(29,'cg11b'));S.bounty=729;
     const ev2={i:0,type:'navy',seed:'cg11b'},ti2=navyCardTier(ev2),f2=navyCardFoe(ev2),self=selfSide(),
      m2=ti2.key==='weak'?CFG.V98_SANC_MULT_W:(ti2.key==='strong'?CFG.V98_SANC_MULT_S:CFG.V98_SANC_MULT_E);
     const ok2=f2.roster.length===self.roster.length&&
       Math.abs(combatPower(f2,0,'A')/combatPower(self,0,'A')-m2)<.01&&
       f2.roster.every((u,i)=>u.tier===self.roster[i].tier&&u.branch===self.roster[i].branch)&&
       Math.abs(f2.shipF-self.shipF)<1e-9&&f2.morale===self.morale&&Math.abs(f2.maneuver-self.maneuver)<1e-9;
     ok=ok1&&ok2&&
       vevent.toString().indexOf('navyCardFoe(ev)')>=0&&vevent.toString().indexOf('navyCardTier(ev)')>=0&&
       vevent.toString().indexOf('NAVY_CARD_CREW')<0&&eventCard.toString().indexOf('制裁缉盗舰')>=0&&
       eventCard.toString().indexOf('镜像你队编制')>=0;
    }catch(e){ok=false;}
    S=bak;return ok;})(),
   '悬赏 300：战力 = E(T)×档系数、人数 = 同档参考编制；悬赏 729：逐兵镜像己方 30 人（船系数 / 士气 / 机动同源），战力 = 己方 × 0.90 / 1.05 / 1.12；卡面 ≥570 标「制裁缉盗舰 · 镜像你队编制」');
 add('CG12 · V98 三档（绝对档）：弱 0.935 / 平 1.00 / 强 1.05，固定权重 弱 35% / 强 25%，不再随档位推概率',
   CFG.TIER_WEAK===.935&&CFG.TIER_EVEN===1&&CFG.TIER_STRONG===1.05&&CFG.TIER_STRONG_CAP===1.45&&
   CFG.V98_BAND_W===35&&CFG.V98_BAND_S===25&&typeof foeTier==='function'&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.lossStreak=0;
     S.crew=[captainUnit()].concat(makeCrew(11,'cg12'));
     const roll=(T,n)=>{const c={weak:0,even:0,strong:0},mg={weak:9,even:9,strong:9},R=PRNG(seedFor('cg12share|'+T));
      for(let i=0;i<n;i++){const ti=foeTier('敌船',T,R);c[ti.key]++;mg[ti.key]=Math.min(mg[ti.key],ti.mult);}
      return {c:c,mg:mg};};
     const a=roll(0,4000),b=roll(20,4000);
     const shareOk=Math.abs(a.c.weak/40-35)<1.5&&Math.abs(a.c.strong/40-25)<1.5&&Math.abs(a.c.even/40-40)<1.5&&
       Math.abs(b.c.weak/40-35)<1.5&&Math.abs(b.c.strong/40-25)<1.5;
     const multOk=a.mg.weak===.935&&a.mg.even===1&&a.mg.strong===1.05&&b.mg.strong===1.05;
     S.lossStreak=2;let strong=0;for(let i=0;i<200;i++)if(foeTier('敌船',20,PRNG(seedFor('cg12m|'+i))).key==='strong')strong++;
     S.lossStreak=0;S.crew=[captainUnit()].concat(makeCrew(2,'cg12c'));let strong2=0;
     for(let i=0;i<200;i++)if(foeTier('敌船',20,PRNG(seedFor('cg12m|'+i))).key==='strong')strong2++;
     ok=shareOk&&multOk&&strong===0&&strong2===0&&tierLabel('weak','海军巡逻')==='巡逻艇'&&tierLabel('strong','敌船')==='倾巢主力';
    }catch(e){ok=false;}
    S=bak;return ok;})(),
   'T0 与 T20 同为 弱 35% / 平 40% / 强 25%（档位只改 E(T) 不改概率）；倍率 0.935 / 1.00 / 1.05；连败 2 次或可战 ≤3 人不出强档');
 add('CG13 · 档位战前明示：遭遇存档位，战斗页 / 事件卡先写旗号；胜仗收益随档放大',
   encounter.toString().indexOf('tierMult:ti.mult')>=0&&
   renderBattle.toString().indexOf('看旗号')>=0&&renderBattle.toString().indexOf('tierRel')>=0&&
   eventCard.toString().indexOf('看旗号')>=0&&eventCard.toString().indexOf('navyCardTier(ev)')>=0&&
   eventCard.toString().indexOf('npcTier(ev,p)')>=0&&fight.toString().indexOf('tM')>=0&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.salt=7;S.bounty=40;S.rep=40;
     S.ship=shipData('sloop');S.crew=[captainUnit()].concat(makeCrew(11,'cg13'));
     S.encounter=null;S.page='voyage';
     encounter('敌船',PRNG(seedFor('cg13e')));
     const e=S.encounter,okE=!!e&&(e.tier==='weak'||e.tier==='even'||e.tier==='strong')&&!!e.tierLabel&&e.tierMult>0;
     render();
     const pg=document.getElementById('page-battle').innerHTML;
     ok=okE&&pg.indexOf('看旗号')>=0&&pg.indexOf(e.tierLabel)>=0&&pg.indexOf('你的战力')>=0;
    }catch(x){ok=false;}
    S=bak;save();go(S.page||'port');render();return ok;})(),
   'encounter 记 tier / tierLabel / tierMult；battle 页与事件卡先写「看旗号：…」；战利品与声望 × 档位倍率');
 add('CG14 · 航线 NPC 也抽绝对档三档：同卡同档，弱 < 平 < 强（E(T) × 0.935 / 1.00 / 1.05），身份只改权重；卡面明示旗号',
   typeof npcTier==='function'&&typeof npcFoe==='function'&&
   vevent.toString().indexOf('npcFoe(ev,p)')>=0&&vevent.toString().indexOf('npcTier(ev,p)')>=0&&
   vevent.toString().indexOf('skirmish(ev,p.crew')<0&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.salt=11;S.rep=80;S.lossStreak=0;
     S.ship=shipData('brig');S.crew=[captainUnit()].concat(makeCrew(21,'cg14'));
     const p={name:'断指·柯',tag:'走私贩',kind:'smuggler',crew:7,shipF:.85,morale:55,maneuver:4.6};
     const E=v98E(threatOf('敌船'));
     let prev=0,mono=true,det=true,ratioOk=true;
     ['weak','even','strong'].forEach(function(k,idx){
      const ev={i:0,type:'npc',npc:0,seed:'cg14|'+idx};
      ev.ti={key:k,label:tierLabel(k,'smuggler'),mult:k==='weak'?.935:(k==='even'?1:1.05)};
      const f=npcFoe(ev,p),e=combatPower(f,0,'A');
      if(idx>0&&!(e>prev))mono=false;prev=e;
      if(Math.abs(e/E-ev.ti.mult)>.01)ratioOk=false;
      const a=npcFoe(ev,p),b=npcFoe(ev,p);
      if(JSON.stringify(a.roster)!==JSON.stringify(b.roster))det=false;
     });
     const n=4000,cs={weak:0,even:0,strong:0},cr={weak:0,even:0,strong:0};
     for(let i=0;i<n;i++){const sd=seedFor('cg14w|'+i);cs[foeTier('smuggler',3,PRNG(sd)).key]++;cr[foeTier('raider',3,PRNG(sd)).key]++;}
     const weightOk=Math.abs(cs.weak/n-.43)<.02&&Math.abs(cs.strong/n-.19)<.02&&
       Math.abs(cr.weak/n-.29)<.02&&Math.abs(cr.strong/n-.31)<.02&&
       foeTier.toString().indexOf("k==='商队'")>=0&&foeTier.toString().indexOf('w+=8;s-=6')>=0;
     const ev1={i:0,type:'npc',npc:0,seed:'cg14s'};
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:Date.now(),at:Date.now()+60000,fleet:1,mates:[],npcs:[p],events:[]};
     const c=eventCard(ev1);
     ok=mono&&det&&ratioOk&&weightOk&&c.desc.indexOf('看旗号：')>=0&&c.desc.indexOf(ev1.ti.label)>=0&&
       ['weak','even','strong'].indexOf(ev1.ti.key)>=0;
    }catch(x){ok=false;}
    S=bak;return ok;})(),
   'npcFoe = E(T) × 档系数（与玩家战力无关）；同 seed 同结果；走私贩 弱 43% / 强 19%，劫掠队 弱 29% / 强 31%；卡面「看旗号：…」');
 add('CG15 · 缉盗舰三档：悬赏 150 → 档 0，729 → 档 6，同卡同档；敌兵 = E(T) × 档系数，悬赏 ≥570 转制裁镜像',
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.heroes=[];S.salt=5;S.rep=200;S.ship=shipData('frigate');
     S.crew=[captainUnit()].concat(makeCrew(29,'cg15'));
     S.bounty=150;const wl=navyCardWT();
     S.bounty=729;const wh=navyCardWT();
     S.bounty=300;
     const ev={i:0,type:'navy',seed:'cg15n'},t0=navyCardTier(ev),t0b=navyCardTier(ev),f=navyCardFoe(ev),T=threatOf('海军巡逻');
     const normalOk=wl===0&&wh===6&&t0===t0b&&!!t0.label&&['weak','even','strong'].indexOf(t0.key)>=0&&
       t0.label===tierLabel(t0.key,'navyCard')&&Math.abs(combatPower(f,0,'A')-v98E(T)*t0.mult)<1&&
       CFG.WANTED_NAVY_GUILD===150&&CFG.NAVY_CARD_TIER_SPAN===75;
     S.bounty=729;
     const ev2={i:0,type:'navy',seed:'cg15m'},t1=navyCardTier(ev2),f1=navyCardFoe(ev2),self=selfSide();
     const sancOk=f1.roster.length===self.roster.length&&
       f1.roster.every((u,i)=>u.tier===self.roster[i].tier);
     ok=normalOk&&sancOk&&
       vevent.toString().indexOf("ti.key==='strong'?CFG.NAVY_CARD_WANTED_STRONG")>=0&&vevent.toString().indexOf('navyCardTier(ev)')>=0&&
       vevent.toString().indexOf("ti.key==='strong'?1.5")>=0&&
       typeof navyCardRel==='function'&&navyCardRel.toString().indexOf('navyCardFoe(ev)')>=0&&
       eventCard.toString().indexOf('navyCardRel(ev,ti)')>=0;
    }catch(x){ok=false;}
    S=bak;return ok;})(),
   '档位 = floor((悬赏−150)/75) 封 6；悬赏 300 时敌战力 = E(T)×档系数；悬赏 729 时逐兵镜像己方；强档缴获 ×1.5、通缉 +12 / 平 +5 / 弱 +2');
 add('CW1 · 缉盗舰旗号：巡缉艇 / 缉盗舰 / 提督旗舰，海军巡逻仍用巡逻艇 / 巡逻舰 / 旗舰',
   TIER_LABEL_NAVYCARD.weak==='巡缉艇'&&TIER_LABEL_NAVYCARD.even==='缉盗舰'&&TIER_LABEL_NAVYCARD.strong==='提督旗舰'&&
   tierLabel('weak','navyCard')==='巡缉艇'&&tierLabel('strong','navyCard')==='提督旗舰'&&
   tierLabel('weak','海军巡逻')==='巡逻艇'&&tierLabel('even','海军巡逻')==='巡逻舰'&&tierLabel('strong','海军巡逻')==='旗舰'&&
   eventCard.toString().indexOf('海军缉盗舰')>=0&&eventCard.toString().indexOf('缉私')<0&&
   vevent.toString().indexOf('缉盗舰（')>=0,
   '玩家是海盗，官府是缉盗；海军巡逻 NPC 旗号不动');
 add('CW2 · V98 洗白统一口径：入狱 / 投降 / 被押 = 当前悬赏 × 20%–25%（封 25–80）',
   CFG.WANTED_CLEAR_RATE===.2&&CFG.WANTED_CLEAR_SPAN===.05&&CFG.WANTED_CLEAR_MIN===25&&CFG.WANTED_CLEAR_MAX===80&&
   wantedClear(150,.2)===30&&wantedClear(150,.25)===38&&wantedClear(100,.2)===25&&wantedClear(100,.25)===25&&
   wantedClear(1000,.25)===80&&wantedClear(0,.2)===0&&wantedClear(20,.25)===20&&wantedClear(30,.2)===25&&wantedClear(300,.2)===60&&wantedClear(300,.25)===75&&
   (()=>{for(let i=0;i<300;i++){const r=wantedClearRate();if(r<.2||r>.25)return false;}return true;})()&&
   surrenderClear.toString().indexOf('wantedClear(S')>=0&&
   imprison.toString().indexOf('clear:clear')>=0&&renderJail.toString().indexOf('if(j.clear===undefined)j.clear=wantedClear(w0)')>=0,
   '150→30–38 / 300→60–75 / 100 保底 25 / 1000 封顶 80 / 0 不洗；洗白不超过当前悬赏；投降 / 被押 / 坐牢同口径');
 add('CW3 · 缉盗舰三档固定权重：弱 25% / 强 30%（平档吃余量 45%），连败 / 残编不出强档',
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.lossStreak=0;S.crew=[captainUnit()].concat(makeCrew(11,'cw3'));
     const cnt=(n)=>{const c={weak:0,even:0,strong:0},R=PRNG(seedFor('cw3|'+n));
      for(let i=0;i<n;i++){const ti=foeTier('navyCard',threatOf('海军巡逻'),R);c[ti.key]++;}return c;};
     const a=cnt(20000);
     S.lossStreak=2;let st=0;for(let i=0;i<400;i++)if(foeTier('navyCard',threatOf('海军巡逻'),PRNG(seedFor('cw3m|'+i))).key==='strong')st++;
     S.lossStreak=0;
     ok=Math.abs(a.weak/200-25)<1.2&&Math.abs(a.strong/200-30)<1.2&&Math.abs(a.even/200-45)<1.5&&
       CFG.V98_BAND_W===35&&CFG.V98_BAND_S===25&&CFG.NAVY_CARD_WANTED_WEAK===2&&CFG.NAVY_CARD_WANTED_EVEN===5&&
       CFG.NAVY_CARD_WANTED_STRONG===12&&st===0&&
       foeTier.toString().indexOf("k==='navyCard'")>=0&&foeTier.toString().indexOf('w-=10;s+=5')>=0;
    }catch(e){ok=false;}
    S=bak;return ok;})(),
   '缉盗舰 w−10 / s+5（35−10=25 弱 / 25+5=30 强 / 平 45）；连败 2 强档 0；打赢按档涨通缉 弱 2 / 平 5 / 强 12（旧 T0 44/35/21 → T6 3/49/48 作废）');
 add('CW4 · C 打赢缉盗舰通缉按档：弱 +2 / 平 +5 / 强 +12',
   CFG.NAVY_CARD_WANTED_WEAK===2&&CFG.NAVY_CARD_WANTED_EVEN===5&&CFG.NAVY_CARD_WANTED_STRONG===12&&
   vevent.toString().indexOf('CFG.NAVY_CARD_WANTED_STRONG')>=0&&vevent.toString().indexOf('evLoot(g);S.gold+=lv.self;S.bounty+=bw')>=0,
   '弱 2 / 平 5 / 强 12（旧全档 +6）');
 add('CW5 · 悬赏猎人：只拦 T≥1 孤狼；强档 / 队伍 ≥2 / T0 不触发；概率 20%+3%T',
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.lossStreak=0;S.salt=3;
     S.crew=[captainUnit()].concat(makeCrew(29,'cw5'));
     const hit=(T,fleet,key,seed)=>{S.bounty=150+T*75;
      S.lobby=fleet>1?{members:new Array(fleet).fill(0).map((x,i)=>({id:'m'+i}))}:null;
      return navyIsHunter({i:0,type:'navy',seed:seed},{key:key});};
     let strong=0,team=0,low=0,h=0;
     for(let i=0;i<200;i++){const s='cw5|'+i;
      if(hit(6,1,'strong',s))strong++;
      if(hit(6,2,'weak',s))team++;
      if(hit(0,1,'weak',s))low++;
      if(hit(6,1,'weak',s))h++;}
     ok=strong===0&&team===0&&low===0&&h>=60&&h<=95&&
       CFG.HUNTER_MIN_T===1&&CFG.HUNTER_RATE_BASE===.2&&CFG.HUNTER_RATE_STEP===.03;
    }catch(e){ok=false;}
    S=bak;return ok;})(),
   'T6 弱/平档改判 38%；强档 / 队伍 ≥2 / T0 均为 0');
 add('CW6 · 悬赏猎人强度：人数 可战×(0.8+0.06T)、阶位 玩家均阶+1 封 5、船系数 1.10+0.04T、机动 ×1.1、士气 85',
   CFG.HUNTER_CREW_BASE===.8&&CFG.HUNTER_CREW_STEP===.06&&CFG.HUNTER_SHIPF_BASE===1.1&&CFG.HUNTER_SHIPF_STEP===.04&&
   CFG.HUNTER_MANEUVER===1.1&&CFG.HUNTER_MORALE===85&&CFG.HUNTER_TIER_MAX===5&&CFG.HUNTER_NAMES.length===6&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.salt=4;S.ship=shipData('frigate');S.bounty=300;
     S.crew=[captainUnit()].concat(makeCrew(29,'cw6'));S.crew.forEach(u=>{u.tier=u.captain?3:2;});
     const ev={i:0,type:'navy',seed:'cw6h'},f=hunterFoe(ev),self=selfSide();
     ok=f.roster.length===Math.ceil(fitCount(S.crew)*(.8+.06*2))&&
       f.roster.every(u=>u.tier>=1&&u.tier<=5)&&Math.abs(f.shipF-1.18)<1e-9&&f.morale===85&&
       Math.abs(f.maneuver-self.maneuver*1.1)<1e-9&&!!hunterName(ev)&&hunterToll(2)===160&&
       eventCard.toString().indexOf('悬赏猎人')>=0&&vevent.toString().indexOf('被押去官府领赏')>=0&&
       vevent.toString().indexOf('hunterFoe(ev)')>=0;
    }catch(e){ok=false;}
    S=bak;return ok;})(),
   'T2：28 人 / 船系数 1.18 / 机动 ×1.10 / 缴买路钱 160 金');
 add('CW7 · 悬赏猎人输赢：买路钱不加通缉；输则同战败入狱并按 V98 洗白（悬赏 × 20%–25%，封 80）',
   CFG.HUNTER_GOLD_BASE===120&&CFG.HUNTER_GOLD_T===50&&CFG.HUNTER_REP===4&&CFG.HUNTER_WANTED===8&&
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.salt=8;S.gold=500;S.bounty=600;S.rep=100;S.ship=shipData('sloop');
     S.crew=[captainUnit()];
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:Date.now(),at:Date.now()+60000,fleet:1,mates:[],npcs:[],
      events:[{i:0,type:'navy',at:Date.now()-1,done:false,seed:'cw7h',ti:{key:'weak',label:'巡缉艇',mult:.7},hunter:true,hname:'血鲨·霍克'}]};
     S.page='voyage';
     vevent('0:1');
     ok=S.gold===180&&!S.jail&&(S.voyage.reveal||'').indexOf('缴买路钱 320 金')>=0&&S.bounty===600;
     S.crew[0].hurt=true;   /* 可战 0 → 必败分支 */
     S.gold=500;S.bounty=600;S.rep=100;
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:Date.now(),at:Date.now()+60000,fleet:1,mates:[],npcs:[],
      events:[{i:0,type:'navy',at:Date.now()-1,done:false,seed:'cw7h',ti:{key:'weak',label:'巡缉艇',mult:.7},hunter:true,hname:'血鲨·霍克'}]};
     vevent('0:0');
     const cl=wantedClear(600);
     ok=ok&&!!S.jail&&S.jail.clear===cl&&S.bounty===600-cl&&S.jail.wanted===600&&cl===CFG.WANTED_CLEAR_MAX&&
       S.rep<100&&imprison.toString().indexOf("v98RepLossDefeat('坐牢')")>=0;
    }catch(e){ok=false;}
    S=bak;return ok;})(),
   'T6 买路钱 320 金；战败入狱洗 80（600×20–25%=120–150 → 封顶 80，余 520），与正常战败同一 imprison，并折名望');
 add('CW8 · 悬赏猎人卡面：迎击 / 缴买路钱 / 逃跑，只写「悬赏猎人」不写缉盗舰',
   (()=>{const bak=S;let ok=false;
    try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.salt=2;S.gold=500;S.bounty=600;S.rep=200;S.ship=shipData('frigate');
     S.crew=[captainUnit()].concat(makeCrew(29,'cw8'));
     const ev={i:0,type:'navy',seed:'cw8card',ti:{key:'weak',label:'巡缉艇',mult:.7},hunter:true,hname:'血鲨·霍克'};
     const c=eventCard(ev);
     ok=c.title.indexOf('悬赏猎人 · 血鲨·霍克')>=0&&c.desc.indexOf('赏金令')>=0&&c.desc.indexOf('约 35 人')>=0&&
       c.opts.map(o=>o.t).join('|')==='⚔ 迎击|缴买路钱 · 320 金|🏃 逃跑';
    }catch(e){ok=false;}
    S=bak;return ok;})(),
   'T6：人数 ceil(30×1.16)=35、买路钱 320 金');
/* ===== v66 船长舱账户名 + 好友交谈 / 船长打劫巡检 ===== */
 add('CX1 · 船长舱明细窗显示当前登录船长名（底条不再重复账号）',(()=>{
   const bakA=ACTIVE;let ok=false;
   try{
    ACTIVE='海狼杰克';render();
    const oldAcct=document.querySelector('#hud [data-r="acct"]');
    showHud();const t=$('modalBody').textContent;closeModal();
    ok=!oldAcct&&t.indexOf('船长舱 · 海狼杰克')>=0&&
      showHud.toString().indexOf("ACTIVE||'未登船'")>=0&&renderRes.toString().indexOf('acct:ACTIVE')>=0;
   }catch(e){ok=false;}
   ACTIVE=bakA;try{render();}catch(e){}return ok;})(),
   '登录名写在船长舱明细标题（退出登录同排）；底条船长舱只放战力四项与资源');
 add('CX2 · 好友列表在线好友都有「交谈」，与组队「申请」同尺寸；弹窗为申请交谈（打招呼 / 打劫）',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.page='lobby';render();
    const talk=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally1"]');
    const apply=document.querySelector('#page-lobby [data-act="lobby"][data-v="apply|ally1"]');
    const talkSail=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally6"]');
    const talkJail=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally7"]');
    ok=!!talk&&!!apply&&!!talkSail&&!!talkJail&&talk.className===apply.className&&
      talk.className.indexOf('iminv')>=0&&lobbyAct.toString().indexOf("'talk|'")>=0;
    talk.click();
    const mb=$('modalBody').textContent;
    ok=ok&&$('modal').className.indexOf('on')>=0&&mb.indexOf('申请交谈')>=0&&mb.indexOf('铜钩·巴罗')>=0&&
      mb.indexOf('打招呼')>=0&&mb.indexOf('打劫')>=0&&
      !!document.querySelector('#modalBody [data-act="talkGreet"][data-v="ally1"]')&&
      !!document.querySelector('#modalBody [data-act="talkRob"][data-v="ally1"]');
    closeModal();
   }catch(e){ok=false;}
   S=bak;return ok;})(),
   '每行在线好友均有 iminv 交谈键（异地 / 航行 / 坐牢者禁用）；同港好友弹窗两选');
 add('CX3 · 船长单挑：高阶胜抢小钱、败者船长进入与海战同一「重伤」状态；同阶双方重伤、不抢钱',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.gold=200;
    const cap=S.crew.find(u=>u.captain),f=friendById('ally1');
    cap.hurt=false;delete cap.hurtAt;cap.tier=3;f.captainTier=2;f.gold=300;f.state='port';f.jail=null;f.capHurtUntil=0;
    talkRob('ally1');
    const g1=S.gold,f1=f.gold,fh=friendCapHurtLeft(f);
    ok=g1===215&&f1===285&&fh>0&&fh<=CFG.HURT_HEAL_SEC&&!cap.hurt&&
      talkRobAmount(300)===15&&talkRobAmount(0)===0&&talkRobAmount(5000)===40&&talkRobAmount(10)===8;
    talkRob('ally1');   /* 对方船长重伤中：拒绝再打 */
    ok=ok&&S.gold===g1&&f.gold===f1;
    f.capHurtUntil=0;cap.tier=1;f.captainTier=4;S.gold=200;f.gold=100;cap.hurt=false;delete cap.hurtAt;
    talkRob('ally1');
    const sameState=cap.hurt===true&&hurtList().indexOf(cap)>=0&&!isFit(cap)&&woundLeft(cap)>0;
    healWounds(0,true);   /* 酒馆歇脚：与海战重伤同一恢复入口 */
    ok=ok&&S.gold===190&&f.gold===110&&sameState&&cap.hurt===false&&friendCapHurtLeft(f)===0;
    cap.hurt=false;delete cap.hurtAt;cap.tier=2;f.captainTier=2;f.capHurtUntil=0;S.gold=200;f.gold=100;
    talkRob('ally1');
    ok=ok&&S.gold===200&&f.gold===100&&cap.hurt===true&&friendCapHurtLeft(f)>0;
   }catch(e){ok=false;}
   S=bak;return ok;})(),
   '3 阶打 2 阶抢 15 金、对方船长重伤 180s / 1 阶打 4 阶被抢 10 金且自己船长进入同一 hurt 重伤状态、歇脚可治 / 同阶双方重伤、0 金变动');
  add('CX4 · 打招呼每位好友每日首次 +1 声望；异地 / 航行 / 坐牢不可交谈（按钮禁用且调用被拒）',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.page='port';S.rep=120;S.gold=100;
    const f=friendById('ally1'),f6=friendById('ally6');
    f.greetDay=undefined;f.capHurtUntil=0;
    talkGreet('ally1');const r1=S.rep;
    talkGreet('ally1');const r2=S.rep;
    f6.state='sail';f6.place=null;const g0=S.gold,rep0=S.rep;
    talkRob('ally6');const noRob=S.gold===g0&&!friendCapHurtLeft(f6);
    showTalk('ally6');
    const noModal=$('modal').className.indexOf('on')<0&&$('toast').textContent.indexOf('异地')>=0;
    talkGreet('ally6');
    const noDistantGreet=S.rep===rep0;
    S.page='lobby';render();
    const dis3=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally3"]');
    const en1=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally1"]');
    const dis6=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally6"]');
    const dis7=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally7"]');
    ok=!!dis3&&dis3.disabled===true&&!!en1&&en1.disabled===false&&!!dis6&&dis6.disabled===true&&
      !!dis7&&dis7.disabled===true&&r1===121&&r2===121&&noRob&&noModal&&noDistantGreet&&S.rep===121&&
      talkGreet.toString().indexOf("f.greetDay!==k")>=0&&showTalk.toString().indexOf('friendHere(f)')>=0&&
      talkRob.toString().indexOf('friendHere(f)')>=0&&renderLobby.toString().indexOf('friendHere(f)')>=0;
   }catch(e){ok=false;}
   S=bak;return ok;})(),
   '同港打招呼每日首次 +1；异港 / 航行 / 坐牢的交谈键禁用，直接调用 showTalk / talkGreet / talkRob 均被拒且不产生效果');

/* ===== v67 航程 90 秒 + 组队「队友准备 → 队长选点 → 船长出发 → 到港留队」巡检 ===== */
 add('CY1 · 航程统一 90 秒：单段 90s / 对角 2 段 135s，事件与保真航线窗都在航程内',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.lobby=null;S.sta=CFG.STA_MAX;S.cargo['粮食']=40;S.bounty=160;
    save();go('port');
    const near=PORTS[(PORTS.indexOf(S.port)+1)%4],diag=PORTS[(PORTS.indexOf(S.port)+2)%4];
    sailTo(near);
    const v1=S.voyage,v1ok=!!v1&&v1.at-v1.start===90000&&v1.segs.length===1&&
      (v1.events||[]).every(e=>e.at<=v1.at);
    stopClock();if(_arriveTimer){clearTimeout(_arriveTimer);_arriveTimer=null;}
    if(_voyageTimer){clearTimeout(_voyageTimer);_voyageTimer=null;}
    S.voyage=null;S.encounter=null;S.sta=CFG.STA_MAX;S.cargo['粮食']=40;
    sailTo(diag);
    const v2=S.voyage,v2ok=!!v2&&v2.at-v2.start===135000&&v2.segs.length===2&&
      (v2.events||[]).every(e=>e.at<=v2.at);
    stopClock();if(_arriveTimer){clearTimeout(_arriveTimer);_arriveTimer=null;}
    if(_voyageTimer){clearTimeout(_voyageTimer);_voyageTimer=null;}
    S.voyage=null;S.encounter=null;
    /* 真人航线快照窗口同样按 90 秒拉长 */
    S.demoMode=false;S.friends=[];const f=registerRealPlayer('甲',S.port);
    const realOk=sendRealToSea(f,S.port,near)&&(f.at-f.start)===Math.round((VOYAGE_SEC+CFG.REAL_ROUTE_SEC)*1000);
    ok=v1ok&&v2ok&&realOk&&VOYAGE_SEC===90;
   }catch(e){ok=false;}
   S=bak;try{save();render();if(typeof go==='function')go(S.page);}catch(e){}return ok;})(),
   '单段 90000ms / 对角 135000ms；全部事件（含 150 通缉保底卡）不越过抵达时刻；真人窗口 ≥90s');
 add('CY2 · 组队出发线：入队默认未准备 → 未准备不能出发 → 逐个 / 全员准备 → 队员视角不能代发',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.lobby=null;S.page='lobby';
    inviteFriend('ally1');inviteFriend('ally2');
    const L=S.lobby;
    const a=!!L&&L.members.length===3&&L.members.filter(m=>m.ready).length===1&&
      L.members.filter(m=>m.id!=='self').every(m=>m.ready===false);
    const b=departBlock(L,S.port).indexOf('未准备')>=0&&!canDepart(L,S.port);
    lobbyAct('readyOne|ally1');
    const c=L.members.find(m=>m.id==='ally1').ready===true&&L.members.find(m=>m.id==='ally2').ready===false&&
      departBlock(L,S.port).indexOf('还有 1 名队员未准备')>=0;
    lobbyAct('readyOne|ally2');
    const d=departBlock(L,S.port)===''&&canDepart(L,S.port);
    S.lobby.view='mate';
    const e=departBlock(L,S.port).indexOf('队员视角')>=0&&!canDepart(L,S.port);
    S.lobby.view='leader';
    const okSrc=inviteFriend.toString().indexOf('ready:false')>=0&&
      lobbyAct.toString().indexOf("'readyOne|'")>=0&&lobbyAct.toString().indexOf("'dest|'")>=0&&
      departBlock.toString().indexOf('未准备')>=0&&renderLobby.toString().indexOf("'readyOne|'+f.id")>=0;
    ok=a&&b&&c&&d&&e&&okSrc;
   }catch(e){ok=false;}
   S=bak;try{render();}catch(e){}return ok;})(),
   '入队 1/3 已准备；未准备 / 队员视角均被 departBlock 拦下；两人逐个准备后放行；列表 / 弹窗有准备键');
 add('CY3 · 队长选点：只能选其它港，出发目的地跟随；sailTo 只认船队目的地；队员视角选点无效',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.lobby=null;S.sta=CFG.STA_MAX;S.cargo['粮食']=40;save();go('port');
    S.page='lobby';
    inviteFriend('ally1');lobbyAct('readyOne|ally1');
    const L=S.lobby,cur=S.port,alt=PORTS.filter(p=>p!==cur);
    lobbyAct('dest|'+cur);const a=L.dest!==cur;
    lobbyAct('dest|不存在港');const b=PORTS.indexOf(L.dest)>=0&&L.dest!==cur;
    const pick=alt[alt.length-1],other=alt.find(p=>p!==pick);
    lobbyAct('dest|'+pick);const c=L.dest===pick;
    sailTo(other);const d=!S.voyage;               /* 目的地不一致：港口出航也走不了 */
    S.lobby.view='mate';lobbyAct('dest|'+other);const e=S.lobby.dest===pick;
    lobbyAct('depart');const f=!S.voyage;           /* 队员视角不能出发 */
    S.lobby.view='leader';lobbyAct('depart');
    const g=!!S.voyage&&S.voyage.to===pick&&S.voyage.fleet===2;
    ok=a&&b&&c&&d&&e&&f&&g;
    stopClock();if(_arriveTimer){clearTimeout(_arriveTimer);_arriveTimer=null;}
    if(_voyageTimer){clearTimeout(_voyageTimer);_voyageTimer=null;}
    S.voyage=null;S.encounter=null;
   }catch(e){ok=false;}
   S=bak;try{save();render();if(typeof go==='function')go(S.page);}catch(e){}return ok;})(),
   '当前港 / 未知港被拒；改选后只能去所选港，港口直点别的港也被拦；队员视角选点与出发均无效；队长出发带 2 船同行');
 add('CY4 · 到港后船队保留并随船进港：全员位置同步、队友准备重置、目的地清空待重选',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.lobby=null;S.sta=CFG.STA_MAX;S.cargo['粮食']=40;save();go('port');
    const start=S.port,dest=PORTS[(PORTS.indexOf(start)+1)%4];
    inviteFriend('ally1');inviteFriend('ally2');
    lobbyAct('readyOne|ally1');lobbyAct('readyOne|ally2');
    const f1=friendById('ally1'),f2=friendById('ally2');
    lobbyAct('depart');
    const a=!!S.voyage;
    finishArrival();
    const L=S.lobby,b=!!L&&L.members.length===3&&S.port===dest;
    const c=!!L&&L.members.every(m=>m.place===dest);
    const d=f1.place===dest&&f2.place===dest&&f1.state==='port'&&f2.state==='port'&&!f1.jail&&!f2.jail;
    const e=!!L&&L.members.find(m=>m.id==='self').ready===true&&
      L.members.filter(m=>m.id!=='self').every(m=>m.ready===false);
    const f=!!L&&L.dest===null&&departBlock(L,S.port).indexOf('目的地')>=0&&!canDepart(L,S.port);
    lobbyAct('readyOne|ally1');lobbyAct('readyOne|ally2');
    lobbyAct('dest|'+start);
    const g=departBlock(L,S.port)===''&&L.dest===start&&canDepart(L,S.port);
    ok=a&&b&&c&&d&&e&&f&&g&&finishArrival.toString().indexOf('syncTeamPort(S.port,true)')>=0&&
      syncTeamPort.toString().indexOf('L.dest=null')>=0;
   }catch(e){ok=false;}
   S=bak;try{save();render();if(typeof go==='function')go(S.page);}catch(e){}return ok;})(),
   '3 船抵达新港仍同队；成员与名册位置同步新港；self 已准备、2 名队友未准备；目的地清空；重新准备选点后可再出发');
 add('CY5 · 出航中被押入狱：船队留在出发港、准备重置、目的地清空；出狱后重新准备可再出发',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.lobby=null;S.sta=CFG.STA_MAX;S.cargo['粮食']=40;S.gold=500;save();go('port');
    const start=S.port,dest=PORTS[(PORTS.indexOf(start)+1)%4];
    inviteFriend('ally1');lobbyAct('readyOne|ally1');lobbyAct('depart');
    const a=!!S.voyage;
    imprison();
    const L=S.lobby,f1=friendById('ally1');
    const b=!!S.jail&&S.port===start&&!!L&&L.members.length===2;
    const c=!!L&&L.members.every(m=>m.place===start)&&f1.place===start&&f1.state==='port';
    const d=!!L&&L.dest===null&&L.view==='leader'&&L.members.find(m=>m.id==='ally1').ready===false;
    release('自赎');
    const e=!S.jail&&S.page==='port'&&!!S.lobby&&departBlock(S.lobby,S.port).indexOf('目的地')>=0;
    lobbyAct('dest|'+dest);
    const e2=departBlock(S.lobby,S.port).indexOf('未准备')>=0;   /* 重新选点后队友仍未准备 */
    lobbyAct('readyOne|ally1');
    const f=departBlock(S.lobby,S.port)===''&&canDepart(S.lobby,S.port);
    ok=a&&b&&c&&d&&e&&e2&&f&&imprison.toString().indexOf('syncTeamPort(S.port,true)')>=0;
    stopClock();if(_arriveTimer){clearTimeout(_arriveTimer);_arriveTimer=null;}
    if(_voyageTimer){clearTimeout(_voyageTimer);_voyageTimer=null;}
    S.voyage=null;S.encounter=null;S.jail=null;
   }catch(e){ok=false;}
   S=bak;try{save();render();if(typeof go==='function')go(S.page);}catch(e){}return ok;})(),
   '出发后入狱 → 回出发港同队 2 人、位置一致、dest 清空、队友未准备；出狱后须重新选点与准备才放行');
 add('CY6 · 组队海上冲突合并全队舰船且伤亡回写各船；到港后好友名册与成员快照同步',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.lobby=null;S.sta=CFG.STA_MAX;S.cargo['粮食']=40;S.gold=400;save();go('port');
    inviteFriend('ally1');
    const m=S.lobby.members.find(x=>x.id==='ally1');
    const foe=buildSide(makeCrew(46,'cy6'),46,1.8,85,4);
    const rep=skirmish({i:77,seed:'cy6skim'},0,0,foe);
    const hurtOrDead=r=>r.filter(u=>!u.alive||u.hurt).length;
    const a=!!m.crew&&hurtOrDead(m.crew)>0;
    const b=!!rep&&rep.S&&rep.S.A&&hurtOrDead(rep.S.A.roster)>0;
    const snap=m.crew.length,toP=PORTS[(PORTS.indexOf(S.port)+1)%4];
    S.voyage={from:S.port,to:toP,sea:0,start:Date.now()-1000,at:Date.now()+8000,segs:[0],hops:1,events:[],mates:[],npcs:[]};
    finishArrival();
    const f=friendById('ally1');
    const c=!!S.lobby&&S.lobby.members.some(x=>x.id==='ally1')&&S.port===toP&&
      f.place===toP&&f.crew.length===snap&&f.crew===S.lobby.members.find(x=>x.id==='ally1').crew;
    ok=a&&b&&c&&skirmish.toString().indexOf('aggregateFleet(ships,foe')>=0;
   }catch(e){ok=false;}
   S=bak;try{save();render();if(typeof go==='function')go(S.page);}catch(e){}return ok;})(),
   '46 人强敌下全队合并应战：队友船也进战斗池并回写伤亡；到港后好友名册与成员快照同源');
 add('CY7 · 1 人空船队不卡出航（港口出航自动散队单人走）；4 名队友后第 5 人被拒',(()=>{
   const bak=S;let ok=false;
   try{
    S=makeDefaultState();S.lobby=null;S.sta=CFG.STA_MAX;S.cargo['粮食']=40;save();go('port');
    const near=PORTS[(PORTS.indexOf(S.port)+1)%4];
    lobbyAct('create');
    const a=!!S.lobby&&S.lobby.members.length===1;
    sailTo(near);
    const b=!S.lobby&&!!S.voyage&&S.voyage.fleet===1;
    stopClock();if(_arriveTimer){clearTimeout(_arriveTimer);_arriveTimer=null;}
    if(_voyageTimer){clearTimeout(_voyageTimer);_voyageTimer=null;}
    S.voyage=null;S.encounter=null;
    S.friends.forEach(f=>{f.place=S.port;f.state='port';f.jail=null;f.garrison=null;});
    inviteFriend('ally1');inviteFriend('ally2');inviteFriend('ally3');inviteFriend('ally4');
    const c=!!S.lobby&&S.lobby.members.length===5;
    inviteFriend('ally5');
    const d=!!S.lobby&&S.lobby.members.length===5&&!S.lobby.members.some(m=>m.id==='ally5');
    ok=a&&b&&c&&d&&CFG.ALLY_MAX===4;
   }catch(e){ok=false;}
   S=bak;try{save();render();if(typeof go==='function')go(S.page);}catch(e){}return ok;})(),
   '新建 1 人队 → 港口出航自动散队按单人 1 船出航；邀请第 5 名队友被拒（上限 4 队友 + 队长）');
 add('BZ1 · 铜徽 7 枚重排：末尾「街」、右侧一列等距（短屏收紧到 6px）、不压左侧面板且不重叠',(()=>{
   const src=layoutCopper.toString(),fw=fitWrap.toString();
   const tops=[],rects=[];
   for(let i=0;i<COPPER.length;i++){const b=$('cop'+i);if(!b)return false;tops.push(parseFloat(b.style.top));rects.push(b.getBoundingClientRect());}
   const step=tops.length>1?tops[1]-tops[0]:0;
   const noOverlap=rects.every((r,i)=>i===0||r.top>=rects[i-1].bottom-1);
   const rightCol=rects.every(r=>r.left>=window.innerWidth*0.82&&r.right<=window.innerWidth+1);
   return COPPER.length===7&&COPPER[6][0]==='街'&&COPPER[6][1]==='street'&&
     document.querySelectorAll('#copper .hot').length===7&&
     typeof COPPER_CY==='undefined'&&src.indexOf('vh*0.112')>=0&&src.indexOf('vh*0.86')>=0&&fw.indexOf('vh*0.078')>=0&&
     tops.every(t=>isFinite(t))&&step>0&&tops[6]-tops[0]>0&&noOverlap&&rightCol;
 })(),'7 枚从 11.2% 起贴在右侧一列（圆 40–49px + 标签，间距 4–6px），短屏自动收紧但不重叠');
 add('BZ2 · V69 存档字段与脏值自检：背包 60 上限、店铺 20 条、统计补 0',(()=>{
   const st=makeDefaultState();
   const okDef=Array.isArray(st.bag)&&st.shop===null&&st.stats.shopSales===0&&st.stats.bought===0&&
     st.stats.destroyed===0&&st.stats.giftsItem===0&&st.friends.every(f=>Array.isArray(f.bag));
   const dirty={name:'小店',items:Array.from({length:25},(_,i)=>({iid:'s'+i,name:'物'+i,price:5,stock:2}))};
   const ns=normShop(dirty);
   const dirtyBag=Array.from({length:70},(_,i)=>({name:'小物'+i,paid:10,from:'店'}));
   const nb=normBag(dirtyBag);
   return okDef&&ns.items.length===20&&nb.length===60&&migrate.toString().indexOf('normBag(st.bag')>=0&&
     migrate.toString().indexOf('normShop(st.shop)')>=0&&migrate.toString().indexOf('f.bag=normBag')>=0;
 })(),'旧档缺 bag/shop 自动补；超 60 件 / 20 条截断');
 add('BZ3 · 上架不扣背包；成交扣买家金币、记店主待领、货进背包、库存 −1',(()=>{
   const src=shopAdd.toString(),buy=buyShopItem.toString(),rc=renderStreet.toString();
   return src.indexOf('S.bag')<0&&src.indexOf('own.items.push')>=0&&
     buy.indexOf('it.stock--')>=0&&buy.indexOf('S.gold-=it.price')>=0&&
     buy.indexOf('sh.due=')>=0&&buy.indexOf('S.bag.push')>=0&&buy.indexOf('paid:it.price')>=0&&
     rc.indexOf('不自动补货')>=0&&renderStreet.toString().indexOf('别人的店铺')>=0;
 })(),'虚拟物自由上架不扣包；无补货逻辑；货款待领');
 add('BZ4 · 背包销毁二次确认不返钱；赠物品走原「赠」窗切换并校验上限',(()=>{
   const bd=bagDestroyOk.toString(),gs=showGift.toString(),gi=giftItemOk.toString();
   return bd.indexOf('S.gold')<0&&bd.indexOf('stats.destroyed')>=0&&typeof bagAsk==='function'&&
     gs.indexOf("'giftTab'")>=0&&gs.indexOf('giftOk')>=0&&gs.indexOf('giftInput')>=0&&
     gi.indexOf('giftPickIid')>=0&&gi.indexOf('streetRead()')>=0&&gi.indexOf('pub.inbox')>=0&&
     gi.indexOf('f.bag=normBag')>=0&&gi.indexOf('CFG.BAG_CAP')>=0&&!!$('bagBtn');
 })(),'销毁不返金币；赠金币旧入口/ID 保留，赠物品进收件箱或好友背包');
 add('BZ5 · 街页状态守卫：只在港可进、重置撤店、登录领货款与收件箱',(()=>{
   const goSrc=go.toString(),eg=enterGame.toString(),rs=reset.toString();
   return goSrc.indexOf("p==='street'")>=0&&goSrc.indexOf('streetEnter()')>=0&&
     eg.indexOf('streetSync(true)')>=0&&eg.indexOf('streetClaimInbox()')>=0&&
     rs.indexOf('streetDropOwn()')>=0&&PORT_PAGES.indexOf('street')>=0&&
     document.getElementById('page-street')!==null&&typeof renderStreet==='function';
 })(),'离港/坐牢无法切街；重置同撤公共街店；登录结算待领与赠礼');
  add('DA1 · V70 异地不可交谈：只有同港好友才可打招呼 / 打劫，异港 / 航行 / 坐牢交谈键禁用',(()=>{
    const bak=S;let ok=false;
    try{
      S=makeDefaultState();S.page='lobby';render();
      const here=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally1"]');
      const far=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally3"]');
      const sail=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally6"]');
      const jail=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally7"]');
      const btns=!!here&&here.disabled===false&&!!far&&far.disabled===true&&!!sail&&sail.disabled===true&&!!jail&&jail.disabled===true;
      const g0=S.gold,rep0=S.rep;
      talkRob('ally4');talkGreet('ally4');showTalk('ally4');
      const noEff=S.gold===g0&&S.rep===rep0&&!friendCapHurtLeft(friendById('ally4'))&&$('modal').className.indexOf('on')<0;
      const src=showTalk.toString()+talkGreet.toString()+talkRob.toString()+renderLobby.toString();
      ok=btns&&noEff&&src.indexOf('friendHere(f)')>=0&&src.indexOf('异地不可交谈')>=0;
    }catch(e){ok=false;}
    S=bak;try{render();}catch(e){}return ok;})(),
    '同港好友交谈键可用；异港 / 航行 / 坐牢好友交谈键禁用，直接调用 showTalk / talkGreet / talkRob 都被拒');
  add('DA2 · V70 航海事件互动键吸底：说明再长也不用下滑就能点到',(()=>{
    let sticky=false;
    try{
      for(const ss of document.styleSheets){
        let rs;try{rs=ss.cssRules;}catch(e){continue;}
        for(const r of rs){
          if(r.selectorText&&r.selectorText.indexOf('.scene-voyage .fl > .fb.evb')>=0&&r.style.position==='sticky'&&
            (r.style.bottom==='0px'||r.style.bottom==='0'))sticky=true;
        }
      }
    }catch(e){}
    return sticky&&renderSailing.toString().indexOf('evb')>=0&&renderGate.toString().indexOf('evb')>=0;
  })(),'事件卡 / 结果卡 / 关隘卡的 .fb.evb 动作条 position:sticky 吸在可视区底部，初始无需下滑');
  add('DA3 · V70/V71 NPC 海盗主动袭击：弱档不动手，平 / 强档按种子定杀心，打招呼 / 无视都会被先手扑上来',(()=>{
    const bak=S;let ok=false;
    try{
      const p={id:'sea4',name:'三桅·乌鲛',kind:'raider',tag:'劫掠小队',crew:11,shipF:1.05,morale:66,maneuver:5.0};
      const mk=key=>({key:key,label:tierLabel(key,'raider'),mult:key==='weak'?.7:(key==='even'?1:1.35),weak:0,strong:0,mercy:false});
      let weakHit=0,eN=0,sN=0,evenHi=null,evenLo=null,strongHi=null,strongLo=null;
      for(let k=0;k<400;k++){
        if(npcPirateAggro({seed:'da3|w|'+k,ti:mk('weak')},p))weakHit++;
        const ee={seed:'da3|r|'+k,ti:mk('even')},es={seed:'da3|r|'+k,ti:mk('strong')};
        if(npcPirateAggro(ee,p)){eN++;if(evenHi===null)evenHi='da3|r|'+k;}else if(evenLo===null)evenLo='da3|r|'+k;
        if(npcPirateAggro(es,p)){sN++;if(strongHi===null)strongHi='da3|r|'+k;}else if(strongLo===null)strongLo='da3|r|'+k;
      }
      const det=weakHit===0&&evenHi!==null&&evenLo!==null&&strongHi!==null&&strongLo!==null&&
        npcPirateAggro({seed:evenHi,ti:mk('even')},p)===true&&npcPirateAggro({seed:evenHi,ti:mk('even')},p)===true&&
        npcPirateAggro({seed:strongHi,ti:mk('strong')},p)===true&&npcPirateAggro({seed:strongLo,ti:mk('strong')},p)===false&&
        isNpcPirate(p)&&isNpcPirate({kind:'pirate'})&&!isNpcPirate({kind:'smuggler'})&&!isNpcPirate({kind:'trader'})&&
        !isNpcPirate({kind:'navy'})&&!isNpcPirate({kind:'pilot'})&&!npcPirateAggro({seed:'da3x',ti:mk('strong')},{kind:'trader'});
      const rateOk=eN>20&&sN>eN&&CFG.NPC_PIRATE_AGGRO_EVEN>0&&CFG.NPC_PIRATE_AGGRO_EVEN<1&&
        CFG.NPC_PIRATE_AGGRO_STRONG>CFG.NPC_PIRATE_AGGRO_EVEN&&CFG.NPC_PIRATE_AGGRO_STRONG<1;
      function run(seed,v,key){
        S=makeDefaultState();S.page='port';S.salt=7;S.sta=CFG.STA_MAX;S.cargo['粮食']=20;S.gold=300;
        sailTo(PORTS[1]);
        S.voyage.npcs=[p];S.voyage.events=[{i:0,type:'npc',npc:0,at:Date.now()-1,done:false,seed:seed,priority:CFG.PRIO_NPC,ti:mk(key)}];
        S.voyage.reveal=null;S.encounter=null;S.jail=null;S.gate=null;S.lobby=null;
        vevent('0:'+v);
        const rev=S.voyage&&S.voyage.reveal||'';
        stopClock();if(_arriveTimer){clearTimeout(_arriveTimer);_arriveTimer=null;}
        if(_voyageTimer){clearTimeout(_voyageTimer);_voyageTimer=null;}
        return rev;
      }
      const a1=run(strongHi,1,'strong'),a0=run(strongHi,0,'strong'),a2=run(strongHi,2,'strong'),
        b1=run(evenLo,1,'even'),b0=run(evenLo,0,'even'),
        c1=run('da3|w|1',1,'weak'),c0=run('da3|w|1',0,'weak');
      ok=det&&rateOk&&
        a1.indexOf('不讲武德')>=0&&a1.indexOf('率先扑了上来')>=0&&
        a0.indexOf('不讲武德')>=0&&a0.indexOf('率先扑了上来')>=0&&
        a2.indexOf('不讲武德')<0&&
        b1.indexOf('不讲武德')<0&&b1.indexOf('打了个招呼')>=0&&
        b0.indexOf('不讲武德')<0&&b0.indexOf('绕开')>=0&&
        c1.indexOf('不讲武德')<0&&c1.indexOf('势大')>=0&&
        c0.indexOf('不讲武德')<0&&c0.indexOf('绕开')>=0&&
        eventCard.toString().indexOf('npcPirateAggro')>=0&&vevent.toString().indexOf('npcPirateAggro')>=0;
    }catch(e){ok=false;}
    finally{
      try{stopClock();if(_arriveTimer){clearTimeout(_arriveTimer);_arriveTimer=null;}if(_voyageTimer){clearTimeout(_voyageTimer);_voyageTimer=null;}}catch(e){}
      S=bak;try{render();if(typeof go==='function'&&S&&S.page)go(S.page);}catch(e){}
    }
    return ok;
  })(),'弱档（你强于对方）绝不先手；平档约 35%、强档约 65% 按种子先手；打招呼 / 无视下弱档放行、平强档照旧；只有劫掠小队 / 海盗会动手');
  add('DA4 · V71 海盗 NPC 扩充与名望成长：4 片海段各 1–2 位劫掠小队（共 6 位），每次出航保底 1 位海盗；敌兵强度随名望档上升',(()=>{
    const bak=S;let ok=false;
    try{
      const raiders=SEA_NPCS.filter(p=>p.kind==='raider'),segSet=new Set(raiders.map(p=>p.seg));
      const covOk=raiders.length===6&&[0,1,2,3].every(x=>segSet.has(x))&&SEA_NPCS.length===13&&
        SEA_NPCS.every(p=>p.name&&p.tag&&p.crew>0&&p.shipF>0&&p.maneuver>0&&p.seg>=0&&p.seg<=3)&&
        typeof routeNpcs==='function'&&routeNpcs.toString().indexOf("p.kind==='raider'")>=0;
      S=makeDefaultState();S.demoMode=false;S.friends=[];
      const routes=[['黑帆港','渔村港'],['渔村港','皇家港'],['皇家港','东方商港'],['东方商港','黑帆港'],
        ['黑帆港','皇家港'],['渔村港','东方商港'],['皇家港','黑帆港'],['东方商港','渔村港']];
      let allHave=true,checked=0;
      for(const r of routes){
        const rt=routeInfo(r[0],r[1]);if(!rt)continue;
        for(let salt=1;salt<=40;salt++){
          S.salt=salt;const out=routeNpcs({from:r[0],to:r[1],segs:rt.segs,start:0,at:60000});
          checked++;
          if(!out.length||out.length>CFG.NPC_MAX||!out.some(p=>p.kind==='raider')){allHave=false;break;}
        }
        if(!allHave)break;
      }
      const p=raiders[0];S.salt=7;S.lossStreak=0;S.ship=shipData('brig');S.crew=[captainUnit()].concat(makeCrew(21,'da4t'));
      const pw=(rep)=>{S.rep=rep;const ev={i:0,type:'npc',npc:0,seed:'da4p|'+rep};return combatPower(npcFoe(ev,p),0,'A');};
      const e0=pw(0),e120=pw(120),e360=pw(360);
      const T0=threatOf('敌船',{rep:0}),T3=threatOf('敌船',{rep:120}),T9=threatOf('敌船',{rep:360});
      S.rep=120;const ev1={i:0,type:'npc',npc:0,seed:'da4|r|0'};
      const want=foeTier('raider',threatOf('敌船'),PRNG(seedFor('npctier|'+ev1.seed+'|'+(S.salt||0))));
      const bonusOk=npcTier(ev1,p).key===want.key&&T0===0&&T3===3&&T9===9&&e360>e120&&e120>e0&&
        npcTier.toString().indexOf('threatOf(')>=0&&npcTier.toString().indexOf('foeTier(')>=0&&
        npcTier.toString().indexOf('NPC_PIRATE_REP_STEP')<0;
      const trader={name:'老盐·梅姨',kind:'trader',seg:1,crew:8,shipF:.9,morale:52,maneuver:3.8};
      const evT={i:0,type:'npc',npc:0,seed:ev1.seed};
      const wantT=foeTier('trader',threatOf('敌船'),PRNG(seedFor('npctier|'+evT.seed+'|'+(S.salt||0))));
      const traderOk=npcTier(evT,trader).key===wantT.key;
      ok=covOk&&allHave&&checked>=8&&bonusOk&&traderOk;
    }catch(e){ok=false;}
    S=bak;return ok;
  })(),'SEA_NPCS 13 位（海盗 6 位，海段 0–3 全覆盖）；8 条航线 ×40 个 salt 出航保底 1 位海盗；V98 敌兵 = E(名望档) × 档系数：0 / 120 / 360 名望 → T0 / T3 / T9，战力逐级上升');
 add('DG1 · 拦路收费涨通缉加速（÷15）：单笔 2–7 点，约 21 周期（5 分钟/周期 ≈105 分钟）到 80 清剿线',(()=>{
   const bak=S;let ok=false;
   try{
     if(CFG.GARRISON_BOUNTY_DIV!==15||CFG.GARRISON_SUPPRESS_WANTED!==80||CFG.GARRISON_PERIOD!==300)throw 0;
     const seq=[5,22,38,53,75,101];
     const tn=seq.map(t=>tollWanted(t));
     const expect=[1,2,3,4,5,7];
     const mapOk=tn.every((x,i)=>x===expect[i]);
     /* 期望：平均收 53.7 金/周期 → ceil(53.7/15)=4 点/周期，21 周期（14 分钟）到 80 */
     const avgW=tollWanted(53.7);
     S=makeDefaultState();S.rep=0;S.bounty=0;S.port='黑帆港';S.gold=1000;S.cargo={};S.salt=0;
     S.garrison={port:'黑帆港',leader:'self',at:Date.now(),next:Date.now()-1,cycles:0,
       tolls:0,tollGold:0,wanted:0,suppress:null,team:[{id:'self',share:1}]};
     let cycles=0,hit80=-1,guard=0;
     while(cycles<40&&guard++<200){
       S.garrison.next=Date.now()-1;S.garrison.suppress=null;stopGarrisonTimer();
       tickGarrison();cycles=S.garrison.cycles;
       if(hit80<0&&S.bounty>=80)hit80=cycles;
     }
     const fast=hit80>0&&hit80<=30&&S.bounty>=80&&S.garrison.wanted>=80;
     const minW=Math.ceil(22/15);
     const maxOk=tollWanted(102)===7&&tollWanted(127)===9&&tollWanted(300)===20;
     ok=mapOk&&avgW===4&&minW===2&&maxOk&&fast&&tollWanted.toString().indexOf('GARRISON_BOUNTY_DIV')>=0;
   }catch(e){ok=false;}
   stopGarrisonTimer();S=bak;try{save();}catch(e){}return ok;
 })(),'单笔 2–7 点；v75 起 5 分钟一周期，约 21 周期≈105 分钟到 80 通缉；之后每周期 35% 概率清剿（平均 ≈14 分钟一波，高通缉也不会次次都来）');
 add('DG2 · V72 真实玩家驻守与进港缴费通道：真人驻守长期有效，过闸/缴费/组队拦截统一判定',(()=>{
   const bak=S;let ok=false;
   try{
     const src=assignFriendGarrison.toString()+friendGarrisonLive.toString()+gateGarrison.toString()+
       activeFriendGarrisonAt.toString()+renderLobby.toString()+inviteFriend.toString()+showInvite.toString()+migrate.toString();
     const srcOk=assignFriendGarrison.toString().indexOf('f.demo===false?0')>=0&&
       gateGarrison.toString().indexOf('friendGarrisonLive')>=0&&
       activeFriendGarrisonAt.toString().indexOf('friendGarrisonLive')>=0&&
       renderLobby.toString().indexOf('friendGarrisonLive')>=0&&
       inviteFriend.toString().indexOf('friendGarrisonLive')>=0&&
       showInvite.toString().indexOf('friendGarrisonLive')>=0&&
       migrate.toString().indexOf('f.demo===false?0')>=0;
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.page='port';S.port='黑帆港';S.gold=600;
     const f=registerRealPlayer('守港·真','渔村港');assignFriendGarrison(f,'渔村港');
     const persist=f.garrison.until===0&&friendGarrisonLive(f)&&activeFriendGarrisonAt('渔村港')===f;
     /* 过了 180 秒也不撤守；演示群友仍按期撤 */
     f.garrison.at=Date.now()-999000;
     const still=friendGarrisonLive(f)&&activeFriendGarrisonAt('渔村港')===f;
     const demoRemain=makeFriends().some(x=>x.garrison&&x.garrison.until>Date.now());
     /* 进港被拦 → 缴费入账到真人名册并涨其通缉 */
     S.voyage={from:'黑帆港',to:'渔村港',segs:[0],start:Date.now()-60000,at:Date.now(),sea:0,mins:10,wx:0};S.sailBack=false;
     const opened=openGateIfAny(),gg=S.gate;
     const gateOk=opened&&!!gg&&gg.owner===f.id&&gateGarrison()===f&&gg.toll>0&&
       gg.toll===tollOf(partyCrewCount(),cargoWorthAt('渔村港'),S.gold);
     const g0=S.gold,fg=f.gold,fb=f.bounty||0,toll=gg?gg.toll:0;
     if(gg){S.gold=toll+10;gatePay();}
     const payOk=!S.gate&&S.port==='渔村港'&&S.gold===10&&f.gold===fg+toll&&f.bounty===fb+tollWanted(toll)&&tollWanted(toll)>=2;
     /* 真人驻守中不可被拉进船队 */
     const locked=friendGarrisonLive(f);
     ok=srcOk&&persist&&still&&demoRemain&&gateOk&&payOk&&locked;
   }catch(e){ok=false;}
   stopClock();S=bak;try{save();}catch(e){}return ok;
 })(),'真人驻守 until=0 不随 180 秒撤守；进港弹关隘卡，缴费转给真人并按其过路费 ÷15 涨通缉；演示群友驻守照旧到期');
add('DI1 · 好友列表禁用「交谈」（异地不可交谈）为中性灰而非红色，启用态走统一按钮',(()=>{
   const src=renderLobby.toString();
   const srcOk=src.indexOf("'ibtn iminv')")>=0&&src.indexOf("，不在同一港口\"','ibtn iminv')")>=0&&
     src.indexOf("'apply|'+f.id,false,'','ibtn iminv'")>=0;
   const bakA=ACTIVE,bakS=S,bakRem=ACCT.rem,gwas=document.getElementById('gate').className==='on';
   let dis=null,en=null,disOk=false,enOk=false;
   try{
     ACTIVE='巡检灰键';S=makeDefaultState();S.demoMode=true;S.friends=makeFriends();S.port='黑帆港';
     hideGate();go('lobby');render();
     const t3=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally3"]');
     const t1=document.querySelector('#page-lobby [data-act="lobby"][data-v="talk|ally1"]');
     if(t3&&t3.disabled){
       const c=getComputedStyle(t3);
       const bg=c.backgroundColor.match(/[\d.]+/g)||[],fg=c.color.match(/[\d.]+/g)||[];
       const sp=Math.max(+bg[0],+bg[1],+bg[2])-Math.min(+bg[0],+bg[1],+bg[2]);
       const spF=Math.max(+fg[0],+fg[1],+fg[2])-Math.min(+fg[0],+fg[1],+fg[2]);
       const lum=0.299*+bg[0]+0.587*+bg[1]+0.114*+bg[2];
       dis={bg:c.backgroundColor,fg:c.color,op:c.opacity,sp:sp,spF:spF,lum:lum};
       /* 灰：通道差小、非红色（红通道不压倒绿蓝）、透明度不被压成残影 */
       disOk=sp<=18&&spF<=24&&+c.opacity>=0.99&&!(+bg[0]>+bg[1]*1.3&&+bg[0]>+bg[2]*1.3)&&lum<110;
     }
     if(t1&&!t1.disabled){
       en={cls:t1.className,bg:getComputedStyle(t1).backgroundColor,op:getComputedStyle(t1).opacity};
       enOk=t1.className.indexOf('ibtn')>=0&&t1.className.indexOf('iminv')>=0&&getComputedStyle(t1).opacity==='1';
     }
   }catch(e){disOk=false;}
   try{
     ACCT.rem=bakRem;
     if(bakA){ACTIVE=bakA;S=bakS;if(gwas)showGate('login','');else hideGate();render();}
     else{ACTIVE=null;S=makeDefaultState();showGate('login','');}
   }catch(e){}
   return !!(srcOk&&disOk&&enOk);
 })(),'异地不可交谈的「交谈」键为中性灰（通道差小、不进红），同港「交谈」「申请」用统一 ibtn 样式');
add('DH1 · 船长舱明细标题旁「退出登录」小标签：点它直接离船回门面并关掉明细窗',(()=>{
   const ls=logout.toString();
   const srcOk=ls.indexOf('save()')>=0&&ls.indexOf("showGate('login'")>=0&&ls.indexOf('closeModal()')>=0&&
     ls.indexOf('ACCT.rem&&ACCT.rem.n===keep')>=0;
   /* 真点一次标题栏标签：走 logout 离船回门面、明细窗关闭，原档保留、记住令牌撤销，随后恢复现场 */
   const bakA=ACTIVE,bakS=S,bakRem=ACCT.rem,gwas=document.getElementById('gate').className==='on';
   let clicked=false,gateOn=false,loggedOut=false,modalNo=false,kept=false,tagOk=false,label='';
   try{
     ACTIVE='巡检离船';S=makeDefaultState();hideGate();go('port');render();
     const k=saveKeyOf('巡检离船');localStorage.setItem(k,JSON.stringify(S));ACCT.rem={n:'巡检离船'};
     showHud();
     const ht=$('modalBody').querySelector('.fh'),tag=ht?ht.querySelector('.lgtag[data-act="logout"]'):null;
     const act=tag&&typeof findAct==='function'?findAct(tag):null;
     label=tag?tag.textContent.trim():'';
     tagOk=!!(tag&&ht.children.length===1&&ht.children[0]===tag&&label==='退出登录'&&
       act&&act.getAttribute('data-act')==='logout'&&$('modal').className.indexOf('on')>=0);
     if(tag){tag.click();clicked=true;}
     gateOn=document.getElementById('gate').className==='on';
     loggedOut=ACTIVE===null;
     modalNo=document.getElementById('modal').className.indexOf('on')<0;
     kept=!!localStorage.getItem(k)&&ACCT.rem===null;
     localStorage.removeItem(k);
   }catch(e){clicked=false;}
   try{
     ACCT.rem=bakRem;
     if(bakA){ACTIVE=bakA;S=bakS;if(gwas)showGate('login','');else hideGate();render();}
     else{ACTIVE=null;S=makeDefaultState();showGate('login','');}
   }catch(e){}
   return !!(tagOk&&srcOk&&clicked&&gateOn&&loggedOut&&modalNo&&kept);
 })(),'退出登录移至船长舱明细标题右侧；点它封存原档、撤销记住令牌并直接回门面；底条点开只出明细');
 add('DJ1 · V77 航行强制战斗卡分类：海盗小艇/缉盗舰/悬赏猎人/起杀心海盗/拦路海军为强制，商队/相遇/未起杀心海盗与普通奇遇不强制，卡面带倒计时',(()=>{
   const bak=S;let ok=false;
   try{
     const src=renderSailing.toString()+renderBattle.toString()+armVoyage.toString()+evAck.toString()+clockTick.toString()+arrive.toString();
     const cfgOk=CFG.VOYAGE_FIGHT_WAIT===30&&typeof cdFire==='function'&&typeof armFightCd==='function'&&
       typeof pauseFightCd==='function'&&typeof forcedEvOpt==='function'&&typeof forcedDueEv==='function'&&
       typeof releaseVoyageHold==='function'&&typeof fightCdLabel==='function';
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.salt=1;
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:Date.now(),at:Date.now()+60000,reveal:null,holdT:0,fight:null,mates:[],npcs:[],events:[]};
     const evP={type:'pirate',done:false},evN={type:'navy',done:false},evM={type:'merchant',done:false},evMeet={type:'meet',done:false},evCalm={type:'calm',done:false};
     S.voyage.npcs=[{kind:'navy',name:'x'},{kind:'raider',name:'p',id:'pr'}];
     const evNav={type:'npc',npc:0,done:false};
     S.bounty=10;const navLow=forcedEvOpt(evNav)===0;
     S.bounty=90;const navMid=forcedEvOpt(evNav)===2;
     S.bounty=160;const navHigh=forcedEvOpt(evNav)===2;
     S.bounty=0;
     const raw=forcedEvOpt(evP)===0&&forcedEvOpt(evN)===0&&forcedEvOpt(evM)===null&&forcedEvOpt(evMeet)===null&&forcedEvOpt(evCalm)===null;
     S.voyage.npcs=[{kind:'raider',name:'p',id:'pr',tag:'劫掠小队'}];
     let aggHit=false,aggMiss=false;
     for(let k=0;k<80&&(!aggHit||!aggMiss);k++){
       const ev={type:'npc',npc:0,done:false,seed:'dj1|'+k,ti:{key:'strong',label:'强',mult:1.35,weak:0,strong:0,mercy:false}};
       const ag=npcPirateAggro(ev,S.voyage.npcs[0]),fo=forcedEvOpt(ev);
       if(ag&&fo===2)aggHit=true;else if(!ag&&fo===null)aggMiss=true;
     }
     const evW={type:'npc',npc:0,done:false,seed:'dj1w',ti:{key:'weak',label:'弱',mult:.7,weak:0,strong:0,mercy:false}};
     const weakNever=!npcPirateAggro(evW,S.voyage.npcs[0])&&forcedEvOpt(evW)===null;
     const srcOk=src.indexOf('evCd')>=0&&src.indexOf('bcd')>=0&&src.indexOf('forcedDueEv')>=0&&
       src.indexOf('releaseVoyageHold')>=0&&renderSailing.toString().indexOf('⏸')>=0&&
       armVoyage.toString().indexOf('armFightCd')>=0&&evAck.toString().indexOf('releaseVoyageHold')>=0&&
       arrive.toString().indexOf('forcedDueEv')>=0&&clockTick.toString().indexOf('forcedDueEv')>=0&&
       renderBattle.toString().indexOf('fightCdLabel')>=0&&fightCdLabel.toString().indexOf('自动打招呼放行')>=0&&
       endEncounter.toString().indexOf('releaseVoyageHold')>=0&&renderBattle.toString().indexOf('继续航行')>=0&&fightCdLabel.toString().indexOf('自动迎击')>=0;
     ok=cfgOk&&navLow&&navMid&&navHigh&&raw&&aggHit&&aggMiss&&weakNever&&srcOk;
   }catch(e){ok=false;}
   S=bak;return ok;
 })(),'强制：海盗小艇/缉盗舰/悬赏猎人/起杀心海盗/拦路海军（通缉<80 自动打招呼放行，给钱/死活不论档迎击）；商队/相遇/未起杀心海盗/普通奇遇不强制；卡面 #evCd/#bcd 30 秒倒计时');
 add('DJ2 · V77 强制战斗卡冻结航程：到点不抵港；手动付费绕开后结果卡仍冻结，确认后时间线整体顺延、剩余航程不丢',(()=>{
   const bakS=S,bakA=ACTIVE;let ok=false;
   try{
     ACTIVE='巡检V77';hideGate();S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.port='黑帆港';S.gold=500;S.sta=100;S.jail=null;S.bounty=0;S.salt=3;
     const now=Date.now();
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:now,at:now+1200,staCost:1,fleet:1,mins:10,reveal:null,holdT:0,fight:null,
       mates:[],npcs:[],events:[{i:0,type:'pirate',at:now-100,done:false,priority:1,seed:'dj2|0'},
         {i:1,type:'calm',at:now+900,done:false,priority:1,seed:'dj2|1'}]};
     go('voyage');armVoyage();render();
     const v=S.voyage;
     const frozen=!!v.holdT&&!!v.fight&&v.fight.i===0&&v.fight.left>29000&&
       document.querySelector('#page-voyage .v5tag').textContent.indexOf('航程暂停')>=0&&
       !!document.getElementById('evCd')&&document.getElementById('evCd').textContent.indexOf('自动')>=0&&
       !!_fcdTimer&&!!_fcdTick;
     const beforeAt=v.at;
     v.at=Date.now()-10;   /* 模拟原定抵达时刻已到 */
     clockTick();const noArr1=S.page==='voyage'&&!!S.voyage&&!S.encounter;
     arrive(voyageRng(),0);const noArr2=S.page==='voyage'&&!!S.voyage&&!S.encounter&&!S.voyage.events[0].done;
     v.at=beforeAt;
     vevent('0:2');
     const paid=S.gold===470&&v.events[0].done===true&&/交涉/.test(v.reveal||'')&&!!v.holdT;
     arrive(voyageRng(),0);const stillHold=S.page==='voyage'&&!!S.voyage;
     evAck();
     const remAfter=v.at-Date.now(),e1After=v.events[1].at-Date.now();
     const rel=!v.holdT&&v.fight===null&&v.reveal===null&&remAfter>900&&remAfter<=1250&&e1After>3700&&e1After<=4100;
     ok=frozen&&noArr1&&noArr2&&paid&&stillHold&&rel;
     v.events.forEach(e=>e.done=true);
   }catch(e){ok=false;}
   stopFightCd();stopClock();if(typeof _arriveTimer!=='undefined'&&_arriveTimer){clearTimeout(_arriveTimer);_arriveTimer=null;}if(typeof _voyageTimer!=='undefined'&&_voyageTimer){clearTimeout(_voyageTimer);_voyageTimer=null;}
   S=bakS;try{if(bakA){ACTIVE=bakA;hideGate();}else{ACTIVE=null;showGate('login','');}}catch(e){}
   try{localStorage.removeItem(saveKeyOf('巡检V77'));}catch(e){}
   return ok;
 })(),'强制卡出现即冻结航程：原定抵达时刻到也不许抵港（clockTick/arrive 双守卫）；手动处理→结果卡→点继续航行后 at/start/后续事件整体顺延，剩余 ~1.2s 保留');
 add('DJ3 · V77 倒计时到点自动迎击 + 后台/离船暂停续接 + 战斗页 30 秒自动开战 + 旧档迁移 + 低通缉海军自动打招呼放行',(()=>{
   const bakS=S,bakA=ACTIVE;let ok=false;
   try{
     ACTIVE='巡检V77b';hideGate();S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.port='黑帆港';S.gold=500;S.sta=100;S.jail=null;S.bounty=0;S.salt=41;
     const now=Date.now();
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:now,at:now+60000,staCost:1,fleet:1,mins:10,reveal:null,holdT:0,fight:null,
       mates:[],npcs:[],events:[{i:0,type:'pirate',at:now-100,done:false,priority:1,seed:'dj3|0'}]};
     go('voyage');armVoyage();render();
     const v=S.voyage,left0=v.fight.left;
     v.fight.at=Date.now()-700;
     pauseFightCd();
     const paused=v.fight.at===0&&v.fight.left<left0-500&&v.fight.left>left0-900&&!_fcdTimer&&!_fcdTick;
     armFightCd();
     const resumed=v.fight.at>0&&v.fight.left<=left0-500&&v.fight.left>=left0-1000&&!!_fcdTimer&&!!_fcdTick;
     v.fight.left=0;v.fight.at=0;cdFire();
     const auto=!S.encounter&&S.page==='voyage'&&!!S.voyage&&v.events[0].done===true&&
       typeof v.reveal==='string'&&/小艇/.test(v.reveal)&&!!v.holdT&&v.fight===null&&!_fcdTimer&&!_fcdTick;
     v.events.forEach(e=>e.done=true);
     /* 战斗页倒计时：到点自动开战 */
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:Date.now(),at:Date.now()+60000,staCost:1,fleet:1,mins:10,reveal:null,holdT:0,fight:null,mates:[],npcs:[],events:[]};
     S.page='voyage';encounter('敌船',PRNG(seedFor('dj3|e')));
     const e=S.encounter;
     const bcd=!!e&&typeof e.left==='number'&&e.left>0&&!!_fcdTimer&&!!document.getElementById('bcd')&&document.getElementById('bcd').textContent.indexOf('自动')>=0;
     e.left=0;e.at=0;cdFire();
     const autoFight=!!S.lastReport&&S.page==='battle'&&!_fcdTimer;
     /* 旧档迁移 */
     const st=JSON.parse(JSON.stringify(makeDefaultState()));
     st.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:now,at:now+30000,mins:10,reveal:null,mates:[],npcs:[],events:[{i:0,type:'calm',at:now+5000,done:false,priority:1,seed:'s'}]};
     const mg=migrate(st);
     const mig=!!mg.voyage&&mg.voyage.holdT===0&&mg.voyage.fight===null;
     /* 拦路海军 <80：超时自动打招呼放行 */
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.port='黑帆港';S.gold=500;S.sta=100;S.jail=null;S.bounty=10;S.rep=50;S.salt=21;
     const t2=Date.now();
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:t2,at:t2+60000,staCost:1,fleet:1,mins:10,reveal:null,holdT:0,fight:null,
       mates:[],npcs:[{id:'npcd',name:'巡防·巡检测',kind:'navy',seg:0,shipF:1,crew:6}],
       events:[{i:0,type:'npc',npc:0,at:t2-100,done:false,priority:1,seed:'dj3|n'}]};
     go('voyage');armVoyage();render();
     const label0=document.getElementById('evCd').textContent;
     S.voyage.fight.left=0;S.voyage.fight.at=0;cdFire();
     const greet=/打了个招呼/.test(S.voyage.reveal||'')&&S.rep===52&&S.ship.dur===100&&!S.encounter&&label0.indexOf('自动打招呼放行')>=0;
     /* 拦截逃跑失败进战斗：战报继续 → 回航程续走，不直接抵港；战败漂流才回港 */
     ACTIVE='巡检V77c';S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.port='黑帆港';S.gold=500;S.sta=100;S.jail=null;S.bounty=90;S.salt=22;
     const t3=Date.now();
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:t3,at:t3+60000,staCost:1,fleet:1,mins:10,reveal:null,holdT:t3,fight:null,
       mates:[],npcs:[],events:[{i:0,type:'calm',at:t3+5000,done:true,priority:1,seed:'dj3|c'}]};
     S.encounter={kind:'海军巡逻',T:0,left:30000,at:Date.now(),pinned:false,enemy:buildSide(makeCrew(6,'dj3z'),6,1,50,4)};
     S.lastReport={kind:'大胜',summary:['击退'],loot:0,bounty:0,ticks:1};S.sailBack=false;go('battle');render();
     const midBtn=(document.querySelector('#page-battle [data-act="endEncounter"]')||{}).textContent||'';
     const midBefore=!!S.voyage&&S.voyage.holdT>0&&S.page==='battle';
     endEncounter();
     const midOk=midBefore&&midBtn.indexOf('继续航行')>=0&&S.page==='voyage'&&!!S.voyage&&!S.encounter&&!S.voyage.holdT&&!S.lastReport&&
       S.voyage.at-Date.now()>59000&&!
_fcdTimer;
     S.encounter={kind:'海军巡逻',T:0,left:30000,at:Date.now(),pinned:false,enemy:buildSide(makeCrew(6,'dj3y'),6,1,50,4)};
     S.lastReport={kind:'战败',summary:['败'],loot:0,bounty:0,ticks:1};S.sailBack=true;S.voyage.holdT=Date.now();go('battle');render();
     endEncounter();
     const loseOk=S.page==='port'&&S.port==='黑帆港'&&!S.voyage&&!S.encounter;
     ok=paused&&resumed&&auto&&bcd&&autoFight&&mig&&greet&&midOk&&loseOk;
   }catch(e){ok=false;}
   stopFightCd();stopClock();if(typeof _arriveTimer!=='undefined'&&_arriveTimer){clearTimeout(_arriveTimer);_arriveTimer=null;}if(typeof _voyageTimer!=='undefined'&&_voyageTimer){clearTimeout(_voyageTimer);_voyageTimer=null;}
   S=bakS;try{if(bakA){ACTIVE=bakA;hideGate();}else{ACTIVE=null;showGate('login','');}}catch(e){}
   try{localStorage.removeItem(saveKeyOf('巡检V77b'));}catch(e){}
   return ok;
 })(),'倒计时仅前台走表：pauseFightCd 扣已走并停表、恢复不重置；到点海盗小艇自动接舷开打并出结果卡；战斗页到点自动开战；旧档补 holdT=0/fight=null；低通缉拦路海军超时自动打招呼放行 +2 声望');

add('DK1 · V98 绝对档：牌面 = E(T)×档系数（高配/小编制/传奇舰长都同基准）/ 清剿卡后台暂停续接 / 结果卡后下一事件 4 秒',(()=>{
   const bakS=S,bakA=ACTIVE;let ok=false;
   try{
     /* ⑤ 敌方总战力贴合档位倍率：常规、高配（六阶船长+英雄+炮击队）、小编制海军带传奇舰长 */
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.port='黑帆港';S.sta=100;S.jail=null;S.heroes=[];
     S.crew=[captainUnit()];for(let ci=1;ci<12;ci++)S.crew.push({id:'dk'+ci,shipId:'self',branch:BRANCH[ci%4],tier:2,alive:true,hurt:false,xp:0}); /* V87：常规档给足 12 人编制（原默认单人 P0=1 被下限钳住） */
     const P0=combatPower(selfSide(),0,'A'),sd0=seedFor('dk1|a'),f0=makeEnemy(sd0,PRNG(sd0),false,3,P0,1);
     const r0=combatPower(f0,0,'A')/v98E(3);   /* V98：绝对档口径 —— 敌战力 = E(3) × 档系数（A 列） */
     S.ship=shipData('galleon');S.heroes=['gunner'];
     const hc=[captainUnit()];hc[0].tier=6;
     for(let i=1;i<50;i++)hc.push({id:'hk'+i,shipId:'self',branch:'炮击',tier:5,alive:true,hurt:false,xp:0});
     S.crew=hc;
     const P1=combatPower(selfSide(),0,'A'),ms=[CFG.TIER_WEAK,CFG.TIER_EVEN,CFG.TIER_STRONG];
     const r1=ms.map((m,i)=>{const sd=seedFor('dk1|h'+i),fo=makeEnemy(sd,PRNG(sd),false,6,P1,m);return combatPower(fo,0,'A')/v98E(6);});
     const okHigh=r1.every((r,i)=>Math.abs(r-ms[i])<0.01);
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.port='黑帆港';S.sta=100;S.jail=null;S.heroes=[];
     S.ship=shipData('sloop');S.crew=[captainUnit(),{id:'s1',shipId:'self',branch:'炮击',tier:2,alive:true,hurt:false,xp:0},{id:'s2',shipId:'self',branch:'帆缆',tier:1,alive:true,hurt:false,xp:0}];
     const P2=combatPower(selfSide(),0,'A');
     const r2=ms.map((m,i)=>{const sd=seedFor('dk1|s'+i),fo=makeEnemy(sd,PRNG(sd),true,6,P2,m);return combatPower(fo,0,'A')/v98E(6);});
     const okSmall=r2.every((r,i)=>Math.abs(r-ms[i])<0.01);
     const srcE=v98Foe.toString().indexOf('(1+r.buff)*k-1')>=0&&makeEnemy.toString().indexOf('v98Foe(v98E(')>=0;
     /* ⑥ 清剿卡后台暂停：前台走 0.7 秒 → 暂停扣时停表 → 回来从剩余续接；旧档迁移补 left */
     ACTIVE='巡检V78';hideGate();S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.port='黑帆港';S.gold=500;S.sta=100;S.jail=null;S.bounty=90;S.salt=51;
     const now=Date.now();
     S.garrison={port:'黑帆港',leader:'self',at:now,next:now+300000,cycles:0,tolls:0,tollGold:0,wanted:0,suppress:null,team:[{id:'self',share:1}],wave:0,raidN:0,gid:1};
     S.garrison.suppress=openRaid(S.garrison,now-800);
     armGarrison();
     const sup=S.garrison.suppress;
     const armed0=_suppressTimer!==null&&_suppressTick!==null&&sup.at>0;
     sup.at=Date.now()-700;
     const s0=sup.left;
     pauseSuppress();
     const p1=sup.at===0&&sup.left<=s0-500&&sup.left>=s0-900&&_suppressTimer===null&&_suppressTick===null&&
       typeof suppressCdLeft(sup)==='number'&&suppressCdLeft(sup)===sup.left;
     const oldL=sup.left;
     armGarrison();
     const resumed=sup.at>0&&sup.left<=oldL&&sup.left>=oldL-150&&_suppressTimer!==null&&_suppressTick!==null;
     stopGarrisonTimer();
     const st=JSON.parse(JSON.stringify(makeDefaultState()));
     st.port='黑帆港';
     st.garrison={port:'黑帆港',leader:'self',at:now+1000,next:now+300000,cycles:0,tolls:0,tollGold:0,wanted:0,team:[{id:'self',share:1}],wave:0,raidN:0,gid:1,
       suppress:{at:now-5000,due:now+20000,T:2,mult:1.12,wave:0,idx:0,pinned:false}};
     /* 用确定时刻折算：旧档只有 at/due 时 left=due−at 保留原截止点 */
     const mg=migrate(st),sp=mg.garrison&&mg.garrison.suppress;
     const bad=JSON.parse(JSON.stringify(st));bad.garrison.next='x';bad.cargo['木材']='oops';bad.cargo['粮食']=-5;delete bad.cargo['香料'];
     const mb=migrate(bad);
     const mig=!!sp&&sp.left===25000&&sp.at===now-5000&&typeof mb.garrison.next==='number'&&isFinite(mb.garrison.next)&&
       mb.cargo['木材']===0&&mb.cargo['粮食']===0&&mb.cargo['香料']===0;
     /* ⑦ 结果卡确认后下一事件 4 秒（旧 1.5 秒），冻结中按航程钟记 */
     const vnow=Date.now();
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.port='黑帆港';S.jail=null;S.salt=52;
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:vnow,at:vnow+120000,staCost:1,fleet:1,mins:10,reveal:'结果',holdT:0,fight:null,
       mates:[],npcs:[],events:[{i:0,type:'calm',at:vnow-1,done:true,seed:'dk1|0',priority:1},{i:1,type:'calm',at:vnow+30000,done:false,seed:'dk1|1',priority:1}]};
     S.page='voyage';evAck();
     const nextGap=S.voyage.events[1].at-Date.now();
     const waitOk=CFG.EVENT_PULL_WAIT===4&&nextGap>3300&&nextGap<=4100&&pullNextEvent.toString().indexOf('EVENT_PULL_WAIT')>=0&&
       pullNextEvent.toString().indexOf('holdT||Date.now()')>=0;
     ok=Math.abs(r0-1)<0.01&&okHigh&&okSmall&&srcE&&armed0&&p1&&resumed&&mig&&waitOk;
   }catch(e){ok=false;}
   stopFightCd();stopClock();stopGarrisonTimer();
   if(typeof _arriveTimer!=='undefined'&&_arriveTimer){clearTimeout(_arriveTimer);_arriveTimer=null;}
   if(typeof _voyageTimer!=='undefined'&&_voyageTimer){clearTimeout(_voyageTimer);_voyageTimer=null;}
   S=bakS;try{if(bakA){ACTIVE=bakA;hideGate();}else{ACTIVE=null;showGate('login','');}}catch(e){}
   try{localStorage.removeItem(saveKeyOf('巡检V78'));}catch(e){}
   return ok;
 })(),'敌战力 = 同档参考队 E(T) × 档系数（弱 0.935 / 平 1.00 / 强 1.05），常规 / 高配 / 小编制三套玩家战力下都同基准（不再按玩家锚定）；清剿卡切后台 at=0 停表、回来后从剩余秒续接；结果卡确认后下一事件 4 秒（旧 1.5 秒）');
 /* ===== V80：坐镇指挥伤亡 + 金币晋升 + 缴获敌货 ===== */
 add('V80-1 · 三组新表就位（晋升金币/坐镇损失/缴获与被夺）',(()=>{
   return CFG.PROMOTE_GOLD.join('/')==='40/80/150/250/400'&&
     CFG.MB_ADV_LINE===.85&&CFG.MB_EVEN_LINE===1.18&&CFG.MB_LOSS_A.advW[0]===.005&&
     CFG.MB_LOSS_A.evenL[0]===.25&&CFG.MB_LOSS_A.underL[1]===.40&&CFG.MB_LOSS_A.evenW[1]===.12&&
     CFG.MB_LOSS_FOE['大胜'][0]===.45&&CFG.MB_LOSS_FOE['战败'][1]===.1&&
     CFG.MB_CARGO_SEIZE===.25&&CFG.MB_CARGO_CASH===.6&&typeof promoteCost==='function'&&
     promoteCost(1)===40&&promoteCost(4)===250&&promoteCost(5)===400&&promoteCost(99)===400;
 })(),'晋升 40/80/150/250/400 · 坐镇按战力比三档（强/均/弱）· 被夺货 25% · 折现 60%');
 add('V80-2 · 金币晋升：经验够但金币不足被拒；够钱扣金升阶',(()=>{
   const bak=S;let ok=false;try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.crew=S.crew.concat(makeCrew(1,'v80b'));
     const u=S.crew.find(x=>!x.captain&&!x.hero);
     u.tier=2;u.xp=xpNeed(2);const need=xpNeed(2),gc=promoteCost(2);
     S.gold=gc-1;const g0=S.gold,t0=u.tier;promote(u.id);
     const blocked=S.gold===g0&&u.tier===t0&&u.xp===need;
     S.gold=gc+5;promote(u.id);
     const paid=S.gold===5&&u.tier===3&&u.xp===0;
     ok=blocked&&paid&&gc===80;
   }catch(e){}finally{S=bak;}return ok;
 })(),'2→3 需 80 金：79 金被拒 / 85 金升阶后剩 5 金');
 add('V80-3 · 晋升文案与 UI 明示金币（免费文案已移除）',(()=>{
   const src=showRoster.toString(),ps=promote.toString();
   return ps.indexOf('promoteCost(u.tier)')>=0&&ps.indexOf('S.gold<gc')>=0&&ps.indexOf('S.gold-=gc')>=0&&
     src.indexOf('promoteCost(u.tier)')>=0&&src.indexOf('免费不耗金币')<0&&src.indexOf("'晋升 '+gc+'金'")>=0&&
     src.indexOf('经验满且金币足够')>=0;
 })(),'名册按钮显示晋升费用；酒馆/名册不再写免费');
 add('V80-4 · 坐镇收尾：每场非撤离战斗补足减员，同 seed 重算一致',(()=>{
   const bak=S;let ok=false;try{
     const A=buildSide(makeCrew(44,'self'),44,1.3,80,6),B=buildSide(makeCrew(44,'e'),44,1,60,4);
     const r1=resolveBattle(A,B,0,seedFor('mb1'));
     const r2=resolveBattle(A,B,0,seedFor('mb1'));
     const hit=r1.mb&&r1.mb.A&&r1.mb.B&&(r1.mb.A.dead+r1.mb.A.hurt+r1.mb.B.dead+r1.mb.B.hurt>0);
     const line=r1.summary.some(x=>x.indexOf('坐镇收尾：我方额外阵亡')===0);
     const deterministic=JSON.stringify(r1.mb)===JSON.stringify(r2.mb)&&r1.ra===r2.ra&&r1.rb===r2.rb;
     const src=resolveBattle.toString();
     ok=hit&&line&&deterministic&&r1.kind===r2.kind&&
       src.indexOf('mbCasualtyPass(S.A,fitA0')>=0&&src.indexOf('mbCasualtyPass(S.B,fitB0')>=0&&
       mbLossRange('险胜','A',.7)[0]===.005&&mbLossRange('险胜','A',1)[0]===.08&&mbLossRange('大胜','A',1.4)[1]===.18&&
       mbLossRange('战败','A',.7)[0]===.18&&mbLossRange('战败','A',1.4)[0]===.30&&mbLossRange('战败','B',1.4)[1]===.10;
   }catch(e){}finally{S=bak;}return ok;
 })(),'固定 seed 重算一致；摘要含坐镇收尾行；双方都补减员');
 add('V80-5 · 坐镇权重：低阶兵比高阶兵更易倒下，船长只重伤',(()=>{
   const bak=S;let ok=false;try{
     const rng=PRNG(seedFor('mbw'));
     const mk=()=>makeCrew(24,'mbw').map((u,i)=>{u.tier=i<12?1:5;u.alive=true;u.hurt=false;u.power=unitPower(u,0,'A');return u;});
     let lowHit=0,highHit=0;
     for(let q=0;q<200;q++){const R=mk();mbCasualtyPass({roster:R},24,rng,CFG.MB_LOSS_A.evenL);
       R.forEach((u,i)=>{if(!u.alive||u.hurt){if(i<12)lowHit++;else highHit++;}});}
     const cap=[{id:'c',captain:true,tier:1,alive:true,hurt:false,power:1}];
     const rc=mbCasualtyPass({roster:cap},1,rng,[1,1]);
     ok=lowHit>highHit&&rc.hurt===1&&rc.dead===0&&cap[0].hurt===true&&cap[0].alive!==false;
   }catch(e){}finally{S=bak;}return ok;
 })(),'200 轮混编对比：见习减员 > 王牌；船长 100% 转重伤');
 add('V80-6 · 缴获敌货按战果进舱/满舱折现；战败被夺 25% 货',(()=>{
   const bak=S;let ok=false;try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.port='黑帆港';S.cargo={};S.ship=shipData('sloop');
     const p1=mbPlunder('商队','aud80a','大胜');
     const got1=p1.total>0||p1.gold>0;
     const full=S.ship.hold;S.cargo={};S.cargo['丝绸']=full;
     const p2=mbPlunder('商队','aud80a','大胜');
     const cashOk=p2.total===0&&p2.gold>0&&Object.keys(p2.taken).length===0;
     S.cargo={};S.cargo['丝绸']=8;S.cargo['朗姆酒']=4;S.cargo['粮食']=1;
     const sz=mbSeizeCargo(CFG.MB_CARGO_SEIZE);
     const lostSum=Object.keys(sz.out).reduce((a,g)=>a+sz.out[g],0);
     const left=GOODS.reduce((a,g)=>a+(S.cargo[g]||0),0);
     const sep=mbPlunder('商队','aud80a','战败');
     ok=got1&&cashOk&&sz.lost===lostSum&&lostSum===4&&left===9&&
       sz.out['丝绸']===2&&sz.out['朗姆酒']===1&&sz.out['粮食']===1&&
       sep.total===0&&sep.gold===0&&foeCargoSpec('商队').lo===3&&foeCargoSpec('海军巡逻').pool.join('/')==='粮食/木材/朗姆酒'&&
       mbPlunder.toString().indexOf('MB_CARGO_TAKE')>=0;
   }catch(e){ok=false;}finally{S=bak;}return ok;
 })(),'商队 3-8 件；满舱全折现 60%；丝绸 8→6、朗姆酒 4→3、粮食 1→0；战败无缴获');
 add('V80-7 · 战前坐镇预估 + 战报缴获/被夺货接线',(()=>{
   const rb=renderBattle.toString(),ft=fight.toString();
   const f=mbForecast(buildSide(makeCrew(12,'self'),12,1,70,4),{roster:makeCrew(10,'e'),eff:10,shipF:1,morale:60,maneuver:4},'商队');
   return rb.indexOf('坐镇预估（我方）')>=0&&rb.indexOf('缴获敌货：')>=0&&rb.indexOf('战败被夺货：')>=0&&
     ft.indexOf('mbPlunder(')>=0&&ft.indexOf('mbSeizeCargo(')>=0&&
     f.indexOf('若胜 → 减员')===0&&f.indexOf('件货')>0;
 })(),'战斗页展示「坐镇预估」；结算挂 plunder/seize 并写日志');
 add('V81-1 · 新号零起点：0 金 / 只有船长 / 单桅船 / 24 粮，门面与 HUD 文案一致',(()=>{
   const st=makeDefaultState();
   const hud=document.querySelector('#hud .resline [data-r="gold"]');
   return st.gold===0&&st.crew.length===1&&st.crew[0].captain===true&&st.ship.id==='sloop'&&st.cargo['粮食']===24&&
     (st.friends||[]).length>0&&st.demoMode===true&&
     showGate.toString().indexOf('新船长白手起家')>=0&&showGate.toString().indexOf('金币 0')>=0&&showGate.toString().indexOf('金币 600')<0&&
     !!hud&&
     makeDefaultState.toString().indexOf('gold:0')>=0&&makeDefaultState.toString().indexOf('crew:[captainUnit()]')>=0&&
     makeDefaultState.toString().indexOf('makeCrew(11')<0;
 })(),'0 金 · 船长 1 人 · 单桅船 · 军粮 24 份；门面写明白手起家');
 add('V81-2 · 空档/坏档回退同样零起点，不再白送 600 金与 11 名水手',(()=>{
   const m=migrate({}),m2=migrate({gold:'x',crew:[]}),m3=migrate({gold:-5,crew:null});
   return m.gold===0&&m.crew.length===1&&m2.gold===0&&m2.crew.length===1&&m3.gold===0&&m3.crew.length===1&&
     m.crew[0].captain===true&&m2.crew[0].captain===true&&m3.cargo&&m3.cargo['粮食']!==undefined&&
     migrate.toString().indexOf('st.gold=0')>=0&&migrate.toString().indexOf('st.crew=[captainUnit()]')>=0&&
     migrate.toString().indexOf('makeCrew(11')<0;
 })(),'空档 / 负金 / 空名册 → 0 金 + 船长 1 人');
 add('V91-1 · 店名/商品名合规过滤：低俗、冒充官方、广告、网址、刷屏、超长都拦，正常名放行',(()=>{
   const bad=['牛逼','超牛逼','牛逼店','黑帆海官方旗舰店','加微信送金币','www.test.com','qq123456','傻.逼','傻 逼','啊啊啊啊a','🍺🍺','这个商品名字实在是太长了'];
   const okList=[['朗姆酒','item'],['玫瑰酒','item'],['五年高考三年模拟','item'],['星瑶的小铺','shop'],['丝愁','shop'],['竹编小船','item'],['清叶茶','item']];
   const badPass=[];for(const x of bad){const kind=x==='黑帆海官方旗舰店'?'shop':'item';if(modNameCheck(x,kind).ok)badPass.push(x);}
   const okFail=[];for(const [x,k] of okList)if(!modNameCheck(x,k).ok)okFail.push(x);
   return badPass.length===0&&okFail.length===0&&CFG.SHOP_ITEM_MAX===8&&
     shopNameCheck.toString().indexOf("modNameCheck(raw,'shop')")>=0&&
     shopAdd.toString().indexOf("modNameCheck(")>=0&&cloudShopAdd.toString().indexOf("modNameCheck(")>=0&&
     cloudShopOpen.toString().indexOf("modNameCheck(")>=0&&cloudShopRename.toString().indexOf("modNameCheck(")>=0&&
     renderStreet.toString().indexOf('须过合规检查')>=0;
 })(),'12 个违规名全拦、7 个正常名放行；本地+云端开张/改名/上架入口均先过审');
 add('V92-1 · 注册船长名同词表过滤：违规/纯数字/超长全拦，正常名放行；仅注册拦、登录不拦',(()=>{
   const bad=['傻逼船长','黑帆官方','旗舰店长','微信加我','fuck船长','shit队长','ＳＨＩＴ王','ｆｕｃｋ船长','12345','____','啊啊啊啊啊','LongCaptainName13'];
   const okL=['菲利普','星瑶','CaptainJack','黑帆_01','风帆','Jack_Sparrow','a1','贝利亚大帝','竹下清叶'];
   const badPass=[],okFail=[];
   bad.forEach(x=>{if(modNameCheck(x,'captain').ok)badPass.push(x);});
   okL.forEach(x=>{if(!modNameCheck(x,'captain').ok)okFail.push(x);});
   const cs=cloudGateSubmit.toString(), gs=gateSubmit.toString();
   const regOnly=cs.indexOf("if(GATE_MODE === 'reg'){ var nk = modNameCheck(name, 'captain')")>=0 && gs.indexOf("if(GATE_MODE==='reg'){var nk=modNameCheck(name,'captain')")>=0;
   return badPass.length===0 && okFail.length===0 && regOnly && modNameCheck('海风小铺','shop').ok && modNameCheck('玫瑰酒','item').ok && !modNameCheck('官方旗舰店','shop').ok;
 })(),'12 个违规/异常船长名全拦、9 个正常名放行；cloudGateSubmit 与本地 gateSubmit 均只在注册分支过滤');
 add('V94-1 · 撤回 V93-E3 明码标价：事件选项只写动作、无代价/风险小字，盲选不确定性由玩家自己统计；保留 E1 降密度',(()=>{
   const bak=S;let ok=true,miss=[],n=0;
   try{
    S=makeDefaultState();S.demoMode=false;S.friends=[];S.lobby=null;S.gold=500;S.bounty=10;S.port='黑帆港';S.sta=100;
    S.voyage={from:'黑帆港',to:'渔村港',sea:0,wx:0,segs:[0],hops:1,start:Date.now(),at:Date.now()+90000,fleet:1,mates:[],npcs:[],events:[],reveal:null,holdT:0,fight:null};
    S.crew=[captainUnit()].concat(makeCrew(4,'v94'));
    const chk=(t,ev)=>{const c=eventCard(ev);if(!c.opts.length){miss.push(t+':empty');ok=false;}c.opts.forEach(o=>{n++;if('h' in o||Object.keys(o).length!==3){ok=false;miss.push(t+':'+o.t);}});};
    ['flotsam','storm','smuggler','calm','derelict','whales','wreck','signal','albatross','isle','pirate','merchant'].forEach((t,i)=>chk(t,{i:0,type:t,seed:'v94h'+i}));
    S.voyage.mates=[{name:'测船',kind:'trader',fleet:1,cargo:{'粮食':3},crew:makeCrew(3,'mm'),from:'黑帆港',to:'渔村港',meetAt:Date.now()}];
    chk('meet-trader',{i:0,type:'meet',mate:0,seed:'v94m1'});
    S.voyage.mates=[{name:'劫掠队',kind:'raider',fleet:2,cargo:{},crew:makeCrew(3,'mr'),from:'黑帆港',to:'渔村港',meetAt:Date.now()}];
    chk('meet-raider',{i:0,type:'meet',mate:0,seed:'v94m2'});
    S.voyage.npcs=[{name:'测商船',tag:'商船',kind:'trader'}];chk('npc-trader',{i:0,type:'npc',npc:0,seed:'v94n1'});
    S.voyage.npcs=[{name:'测海盗',tag:'劫掠小队',kind:'raider'}];chk('npc-raider',{i:0,type:'npc',npc:0,seed:'v94n2'});
    S.voyage.npcs=[{name:'测巡官',tag:'海军',kind:'navy'}];
    [10,90,140].forEach(b=>{S.bounty=b;chk('npc-navy-'+b,{i:0,type:'npc',npc:0,seed:'v94n3'});});
    S.bounty=160;chk('navy-card',{i:0,type:'navy',seed:'v94k1',at:Date.now()});
    S.bounty=260;chk('navy-card-2',{i:0,type:'navy',seed:'v94k2',at:Date.now()});
   }catch(e){ok=false;miss.push('ERR:'+e.message);}
   S=bak;
   const src=eventCard.toString(),rs=renderSailing.toString();
   const blind=src.indexOf('O=(t,k,dis,h)')<0&&src.indexOf('evtip')<0&&src.indexOf('evopt')<0&&rs.indexOf('evtip')<0&&rs.indexOf('evopt')<0&&rs.indexOf('o.h')<0;
   const e1=CFG.EVENT_MAX===8&&CFG.EVENT_BASE_SEC===14&&CFG.EVENT_SPREAD===1;
   return ok&&miss.length===0&&n>=30&&blind&&e1;
 })(),'选项仍是纯动作按钮（如「接舷开打 / 绕开 / 塞钱通过 · 30 金」），不预告风险与收益；E1 降密度保留');
 /* V96：战斗文案去 tick 化 + 并队面板/分账提示 */
 add('V96-1 · 战斗按钮与战报文案改成玩家看得懂：迎击/开战 + 回合（无 tick 字样）',(()=>{
   const rb=renderBattle.toString(), rbv=resolveBattle.toString(), sk=skirmish.toString(), ft=fight.toString();
   const okBtn=rb.indexOf("'⚔ '+(e.kind==='海军巡逻'?'迎击':'开战')")>=0 && rb.indexOf('逐 tick 结算')<0;
   const noTick=rbv.indexOf("' tick")<0 && sk.indexOf("' tick")<0 && ft.indexOf("' tick")<0 && rbv.indexOf('回合')>=0;
   const bkE=S&&S.encounter;let cd='';try{if(S)S.encounter={kind:'海军巡逻'};cd=fightCdLabel('battle',null,5);}catch(e){}finally{if(S)S.encounter=bkE;}
   return okBtn && noTick && cd.indexOf('自动迎击')>=0 && cd.indexOf('tick')<0;
 })(),'按钮「⚔ 迎击 / ⚔ 开战」；士气崩盘/结果/战报日志统一「回合」');
 add('V96-2 · 并队面板同源：组队显示「并队战力」与 ×0.92 衰减说明；team_fight 分账入账提示',(()=>{
   const rb=renderBattle.toString(), hh=cloudHandleEvents.toString();
   return rb.indexOf('并队战力')>=0 && rb.indexOf('并队出战')>=0 && rb.indexOf('CFG.DECAY')>=0 &&
     hh.indexOf("ev.kind === 'team_fight'")>=0 && hh.indexOf('船队并战分账')>=0 &&
     selfSide.toString().indexOf('1-CFG.DECAY*(ships.length-1)')>=0;
 })(),'战前条：我方 N 船 · 并队战力（N 船合计 ×0.92）；队友收到 team_fight 事件日志+弹窗');
/* V97：事件战并队分账 */
 add('V97-1 · 事件战并队分账（本地）：evLoot 按战力份额分给队友、余数归旗舰，vevent 8 处战斗奖励全走 evLoot',(()=>{
   if(typeof evLoot!=='function')return false;
   const vs=vevent.toString(), el=evLoot.toString();
   const nEv=(vs.match(/evLoot\(/g)||[]).length;
   const raw=(vs.match(/S\.gold\s*\+=\s*g\s*[;)]/g)||[]).length;
   return el.indexOf('fleetShips()')>=0 && el.indexOf('splitGold(g,powerShares(ships,0))')>=0 &&
     el.indexOf('ships.length<2')>=0 && el.indexOf('并队 ')>=0 && nEv===8 && raw===5 &&
     vs.indexOf('evLoot(g)')>=0 && vs.indexOf('lv.self')>=0;
 })(),'2 船起按各船综合战力占比分金币（向下取整，余数归旗舰）；声望/通缉/货物仍归旗舰；非战斗事件 5 处不分账');
 add('V97-2 · 云端事件战分账回执与到港结算：team_fight src=event 用「船队事件战分账」，settle 先 cloudTeamPoll(true) 再拼补丁',(()=>{
   const hh=cloudHandleEvents.toString(), st=cloudTeamSettle.toString();
   const i1=st.indexOf('await cloudTeamPoll(true)'), i2=st.indexOf('var patches={}');
   return hh.indexOf("p.src === 'event'")>=0 && hh.indexOf('船队事件战分账')>=0 && hh.indexOf('船队并战分账')>=0 &&
     i1>0 && i2>i1 && i1<st.indexOf("crpc('bs_team'") && st.indexOf("cloudTeam.status!=='sailing'")>=0;
 })(),'队友收到事件战分账日志/弹窗写「船队事件战分账」；普通遭遇战仍写「船队并战分账」；到港写回前先拉船队，避免旧金币覆盖云端已入账份额');
/* V98 修复回归：人数口径 / NPC 海军 T / 制裁 T / 洗白上限 / 赏金阶梯 / 事件战连败 */
 add('V98FIX-1 · 事件卡人数与实战敌兵同源，缉盗舰人数与 navyCardFoe 同源',(()=>{
   const bak=S;let ok=false;
   try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.salt=5;S.rep=80;S.bounty=300;S.lossStreak=0;
     S.ship=shipData('brig');S.crew=[captainUnit()].concat(makeCrew(18,'v98f1'));
     let okA=true;
     ['pirate','merchant'].forEach(function(tp,idx){
       const ev={i:idx,type:tp,seed:'v98f1|'+tp};
       const c=eventCard(ev),n=v98SkirmishFoe(ev).roster.length;
       if(c.title.indexOf('· '+n+' 人')<0||n<3)okA=false;
     });
     const evN={i:3,type:'navy',seed:'v98f1|navy'},tiN=navyCardTier(evN),fN=navyCardFoe(evN);
     ok=okA&&navyCardCrew(tiN)===fN.roster.length&&eventCard(evN).desc.indexOf('（'+fN.roster.length+' 人）')>=0;
   }catch(e){ok=false;}
   S=bak;return ok;})(),'事件卡标题直接取 v98SkirmishFoe 敌兵数；navyCardCrew 与 navyCardFoe 同源');
 add('V98FIX-2 · 航线 NPC 海军与制裁舰的档位 T 统一（卡面与实战同 T）',(()=>{
   const bak=S;let ok=false;
   try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.salt=9;S.rep=80;S.bounty=200;S.lossStreak=0;
     S.ship=shipData('brig');S.crew=[captainUnit()].concat(makeCrew(18,'v98f2'));
     const p={name:'海军巡逻艇',tag:'海军',kind:'navy',crew:12,shipF:.9,morale:60,maneuver:4.6};
     S.voyage={from:'黑帆港',to:'渔村港',sea:0,start:Date.now(),at:Date.now()+60000,events:[],mates:[],npcs:[p]};
     const ev={i:0,type:'npc',npc:0,seed:'v98f2navy'};
     const ti=npcTier(ev,p),f=npcFoe(ev,p),T=threatOf('海军巡逻');
     const rr=Math.abs(combatPower(f,0,'A')/(v98E(T)*ti.mult)-1)<.01;
     const c=eventCard(ev),tin=c.desc.indexOf('T'+Math.round(T)+' 基准')>=0;
     let encOK=false;
     S.encounter=null;S.page='voyage';
     encounter('劫掠',PRNG(seedFor('v98f2')),'sanction',true);
     encOK=!!S.encounter&&S.encounter.T===CFG.FAME_TIER_MAX&&!!S.encounter.sanction;
     ok=rr&&tin&&encOK&&npcFoe.toString().indexOf("p.kind==='navy'?'海军巡逻':'敌船'")>=0;
   }catch(e){ok=false;}
   S=bak;return ok;})(),'NPC 海军改用悬赏档 T 生成且卡面同 T；制裁抢掠舰 T=36（与云端一致）');
 add('V98FIX-3 · 洗白不超过当前悬赏；押人赏金阶梯 / 制裁概率阶梯',(()=>{
   const bak=S;let ok=false;
   try{
     ok=wantedClear(0,.2)===0&&wantedClear(10,.25)===10&&wantedClear(20,.25)===20&&wantedClear(25,.2)===25&&
       wantedClear(100,.2)===25&&wantedClear(1000,.25)===80&&
       v98JailReward(0)===0&&v98JailReward(79)===0&&v98JailReward(80)===360&&v98JailReward(114)===496&&
       v98JailReward(115)===500&&v98JailReward(121)===500&&v98JailReward(190)===500&&v98JailReward(328)===500&&
       v98JailReward(1000)===500&&CFG.V98_JAIL_REWARD_CAP===500;
     S=makeDefaultState();
     const sc=(r)=>{S.rep=r;return v98SanctionChance();};
     ok=ok&&sc(1439)===0&&sc(1440)===0&&Math.abs(sc(1480)-.3)<1e-9&&Math.abs(sc(1520)-.4)<1e-9&&
       Math.abs(sc(1840)-.6)<1e-9&&Math.abs(sc(2200)-.6)<1e-9;
   }catch(e){ok=false;}
   S=bak;return ok;})(),'洗白 min(悬赏, clamp(20–25%,25,80))；赏金 80→360 / 114→496 / 115 起封 500；超档概率 0.3/0.4/封 0.6');
 add('V98FIX-4 · 途中事件战战败也累计 lossStreak（进保底），胜利清零；云端战报优先服务端 pen 明细',(()=>{
   const bak=S;let ok=false;
   try{
     S=makeDefaultState();S.demoMode=false;S.friends=[];S.salt=13;S.lossStreak=0;S.gold=500;S.rep=200;
     S.ship=shipData('sloop');S.crew=[captainUnit()];S.crew[0].hurt=true;   /* 可战 0 → 必败 */
     const foe=buildSide(makeCrew(30,'v98f4'),30,1.8,85,4);
     const rep=skirmish({i:1,seed:'v98f4'},0,0,foe);
     const a=rep.kind==='战败'&&S.lossStreak===1;
     S.lossStreak=2;S.crew=[captainUnit()].concat(makeCrew(8,'v98f4b'));
     const weak=buildSide(makeCrew(1,'v98f4w'),1,.4,20,1);
     const rep2=skirmish({i:2,seed:'v98f4w'},0,0,weak);
     const b=rep2.kind!=='战败'&&S.lossStreak===0;
     const cf=cloudFight.toString(),ft=fight.toString();
     const c=cf.indexOf('!S.lastReport.pen')>=0&&ft.indexOf("S.encounterKind!=='海军巡逻'")>=0;
     ok=a&&b&&c;
   }catch(e){ok=false;}
   S=bak;return ok;})(),'事件战败 lossStreak +1 / 胜清零（与 fight 同口径）；cloudFight 不覆盖服务端 pen');
/* v56：巡检里会临时切页验证关隘/驻守卡，收尾把真实场景切回 S.page，避免工具面板回来后画面与状态错页 */
 try{if(typeof S!=='undefined'&&S&&S.page){render();if(typeof go==='function')go(S.page);}}catch(e){}
 return out;
}
