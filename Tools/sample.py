import csv
import sys
with open(sys.argv[1], 'x', encoding='utf-8', newline='') as file:
    writer = csv.writer(file)
    writer.writerow(['Order ID','Date','Location','Product','Units','Amount','ZIP','Status','Notes'])
    for i in range(1, int(sys.argv[2])+1):
        writer.writerow([f'{i:08d}',f'2026-12-{(i-1)%16+1:02d}', ('West Bank','Mid-City','Garden District','French Quarter')[i%4],
                         ('Breakfast blend','Espresso','Cold brew','Earl Grey','Jasmine tea')[(i*3)%5],
                         (i*23)%57+1,f'${((i*39)%7201)/10:,.2f}',f'{(i*43)%100000:05d}',
                         ('Pending','Complete','Complete','In transit','Complete','Refunded','Complete')[i%7],
                         ('Deliver before noon','Pickup, side entrance','Call on arrival','Leave at desk','Crème brûlée','First line\nSecond line','He said "hello"')[i%7]])
